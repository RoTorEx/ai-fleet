import Foundation
import Darwin

enum LocalProviderAuth: Equatable {
    case signedIn
    case signedOut
    case unknown

    func status(for provider: ProviderDefinition) -> ProviderStatus {
        let state: ProviderStatus.State
        let detail: String
        switch self {
        case .signedIn:
            state = .ok
            detail = "Signed in · quota unsupported"
        case .signedOut:
            state = .noKey
            detail = "Sign in required"
        case .unknown:
            state = .offline
            detail = "Auth status unknown"
        }
        return ProviderStatus(id: provider.id, name: provider.name, state: state,
                              detail: detail, lastUpdated: Date(),
                              quotaState: self == .signedIn ? .unsupported : .unknown)
    }
}

struct ClaudeAuthReader {
    let executableURL: URL?
    var timeout: TimeInterval = 10
    var environment: [String: String]? = nil

    func read() -> LocalProviderAuth {
        readSnapshot().auth
    }

    func readSnapshot(cancellation: LocalCommandCancellation? = nil) -> ClaudeAuthSnapshot {
        guard let executableURL,
              let result = LocalCommandReader.read(executableURL: executableURL,
                                                   arguments: ["auth", "status"], timeout: timeout,
                                                   environment: environment, cancellation: cancellation) else {
            return ClaudeAuthSnapshot(auth: .unknown)
        }
        return Self.decodeSnapshot(result.data, exitCode: result.exitCode)
    }

    static func decode(_ data: Data, exitCode: Int32) -> LocalProviderAuth {
        decodeSnapshot(data, exitCode: exitCode).auth
    }

    static func decodeSnapshot(_ data: Data, exitCode: Int32) -> ClaudeAuthSnapshot {
        struct Response: Decodable {
            let loggedIn: Bool
            let authMethod: String?
            let configDirectory: String?
            let email: String?
            let orgId: String?
            let orgName: String?
            let subscriptionType: String?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            return ClaudeAuthSnapshot(auth: .unknown)
        }
        let auth: LocalProviderAuth
        switch (response.loggedIn, exitCode) {
        case (true, 0): auth = .signedIn
        case (false, 1): auth = .signedOut
        default: auth = .unknown
        }
        return ClaudeAuthSnapshot(auth: auth, authMethod: response.authMethod,
                                  configDirectory: response.configDirectory,
                                  account: auth == .signedIn ? ProviderAccountIdentity(
                                    email: response.email, organizationID: response.orgId,
                                    organizationName: response.orgName, subscriptionType: response.subscriptionType) : nil)
    }
}

struct ClaudeAuthSnapshot {
    let auth: LocalProviderAuth
    var authMethod: String? = nil
    var configDirectory: String? = nil
    var account: ProviderAccountIdentity? = nil
}

/// Owns only the native process started for the current sign-in command.
final class LocalCommandCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var running: (process: Process, wake: DispatchSemaphore)?

    var isCancelled: Bool { lock.withLock { cancelled } }

    fileprivate func start(_ process: Process, wake: DispatchSemaphore) throws -> Bool {
        try lock.withLock {
            guard !cancelled else { return false }
            try process.run()
            running = (process, wake)
            return true
        }
    }

    fileprivate func finished() {
        lock.withLock { running = nil }
    }

    func cancel() {
        lock.withLock {
            guard !cancelled else { return }
            cancelled = true
            guard let running else { return }
            if running.process.isRunning { kill(running.process.processIdentifier, SIGTERM) }
            running.wake.signal()
        }
    }
}

enum LocalCommandReader {
    static func read(executableURL: URL, arguments: [String], timeout: TimeInterval = 10,
                     environment: [String: String]? = nil, cancellation: LocalCommandCancellation? = nil)
        -> (data: Data, exitCode: Int32)? {
        run(executableURL: executableURL, arguments: arguments, timeout: timeout, environment: environment,
            cancellation: cancellation, captureError: false).map { ($0.data, $0.exitCode) }
    }

    /// Like `read`, also returning up to 64 KB of standard error for commands that report
    /// structured errors there.
    static func readWithError(executableURL: URL, arguments: [String], timeout: TimeInterval = 10,
                              environment: [String: String]? = nil) -> (data: Data, error: Data, exitCode: Int32)? {
        run(executableURL: executableURL, arguments: arguments, timeout: timeout, environment: environment,
            cancellation: nil, captureError: true)
    }

    private static func run(executableURL: URL, arguments: [String], timeout: TimeInterval,
                            environment: [String: String]?, cancellation: LocalCommandCancellation?,
                            captureError: Bool) -> (data: Data, error: Data, exitCode: Int32)? {
        let process = Process()
        let output = Pipe()
        let errorOutput = captureError ? Pipe() : nil
        let wake = DispatchSemaphore(value: 0)
        let exited = DispatchSemaphore(value: 0)
        process.executableURL = executableURL
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errorOutput ?? FileHandle.nullDevice
        process.terminationHandler = { _ in
            exited.signal()
            wake.signal()
        }
        do {
            if let cancellation {
                guard try cancellation.start(process, wake: wake) else { return nil }
            } else {
                try process.run()
            }
        } catch {
            return nil
        }
        defer { cancellation?.finished() }
        // Drain while the child runs: a full pipe must not prevent process exit.
        let drain = CommandOutputDrain()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            drain.data = output.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }
        let errorDrain = CommandOutputDrain()
        let errorDrained = DispatchSemaphore(value: 0)
        if let errorOutput {
            DispatchQueue.global(qos: .utility).async {
                let limit = 65_536
                let handle = errorOutput.fileHandleForReading
                var captured = Data()
                while let chunk = try? handle.read(upToCount: limit), !chunk.isEmpty {
                    if captured.count < limit { captured.append(chunk.prefix(limit - captured.count)) }
                }
                errorDrain.data = captured
                errorDrained.signal()
            }
        } else {
            errorDrained.signal()
        }
        let completed = wake.wait(timeout: .now() + timeout) == .success
        let cancelled = cancellation?.isCancelled == true
        guard completed, !cancelled else {
            if !cancelled, process.isRunning { kill(process.processIdentifier, SIGTERM) }
            if exited.wait(timeout: .now() + 0.2) != .success, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            process.waitUntilExit()
            return nil
        }
        guard drained.wait(timeout: .now() + 1) == .success, errorDrained.wait(timeout: .now() + 1) == .success,
              cancellation?.isCancelled != true else { return nil }
        return (drain.data, errorDrain.data, process.terminationStatus)
    }
}

enum GrokAuthReader {
    // The CLI's cache format is private, so any non-empty object counts as a local login.
    static func read(_ url: URL) -> LocalProviderAuth {
        snapshot(url).auth
    }

    static func snapshot(_ url: URL) -> (auth: LocalProviderAuth, entries: [String: Any]) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (.signedOut, [:]) }
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (.unknown, [:]) }
        return (object.isEmpty ? .signedOut : .signedIn, object)
    }
}

enum QwenAuthReader {
    static let subscriptionFile = "subscription_credentials.json"
    static let credentialFiles = ["oauth_creds.json", "credentials.json", subscriptionFile]

    private struct Credentials: Decodable {
        let access_token: String?
        let refresh_token: String?
        let expiry_date: Double?
        let expiresAt: Double?
    }

    // Local credentials indicate a configured OAuth login, not server-verified access.
    static func read(urls: [URL], now: Date = Date()) -> LocalProviderAuth {
        var result = LocalProviderAuth.signedOut
        for url in urls where FileManager.default.fileExists(atPath: url.path) {
            guard let data = try? Data(contentsOf: url) else {
                result = .unknown
                continue
            }
            switch decode(data, now: now, subscription: url.lastPathComponent == subscriptionFile) {
            case .signedIn: return .signedIn
            case .unknown: result = .unknown
            case .signedOut: break
            }
        }
        return result
    }

    /// Qwen Code runs on whatever `security.auth.selectedType` in settings.json names. An API-key
    /// type (for example an Alibaba Model Studio key under "openai") needs no qwen.ai login, so its
    /// key decides the state; the OAuth files are consulted only for qwen.ai sign-in.
    static func read(directory: URL, now: Date = Date()) -> LocalProviderAuth {
        if let settings = try? Data(contentsOf: directory.appendingPathComponent("settings.json")) {
            let dotenv = (try? String(contentsOf: directory.appendingPathComponent(".env"), encoding: .utf8)) ?? ""
            if let auth = decodeSettings(settings, dotenv: dotenv) { return auth }
        }
        return read(urls: credentialFiles.map { directory.appendingPathComponent($0) }, now: now)
    }

    /// True when Qwen Code's settings in `directory` select an API-key provider. Its key lives
    /// in those settings, which only Qwen's own `/auth` should change.
    static func usesAPIKey(directory: URL) -> Bool {
        guard let settings = try? Data(contentsOf: directory.appendingPathComponent("settings.json")) else { return false }
        return decodeSettings(settings) != nil
    }

    /// The API-key provider entry Qwen Code uses: the one whose id is `model.name` and, when
    /// settings pin one, whose base URL is `model.baseUrl` (Qwen's picker tells same-named models
    /// on different endpoints apart that way); the only entry when no model is named.
    /// Authentication and Token Plan detection share it so they never judge different routes.
    static func selectedRoute(root: [String: Any]) -> [String: Any]? {
        let auth = (root["security"] as? [String: Any])?["auth"] as? [String: Any]
        guard let type = auth?["selectedType"] as? String, !type.isEmpty, type != "qwen-oauth" else { return nil }
        let entries = (root["modelProviders"] as? [String: Any])?[type] as? [[String: Any]] ?? []
        let model = root["model"] as? [String: Any]
        guard let name = model?["name"] as? String, !name.isEmpty else { return entries.count == 1 ? entries.first : nil }
        func normalized(_ url: String) -> String {
            var text = url.trimmingCharacters(in: .whitespaces).lowercased()
            while text.hasSuffix("/") { text.removeLast() }
            return text
        }
        let configuredURL = (model?["baseUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pinned = configuredURL.isEmpty ? nil : normalized(configuredURL)
        return entries.first { entry in
            entry["id"] as? String == name && (pinned == nil || (entry["baseUrl"] as? String).map(normalized) == pinned)
        }
    }

    /// nil when settings select qwen.ai OAuth (or nothing), leaving the decision to the token files.
    static func decodeSettings(_ data: Data, dotenv: String = "") -> LocalProviderAuth? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let auth = (root["security"] as? [String: Any])?["auth"] as? [String: Any]
        guard let type = auth?["selectedType"] as? String, !type.isEmpty, type != "qwen-oauth" else { return nil }
        func nonempty(_ value: Any?) -> Bool {
            !((value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        if nonempty(auth?["apiKey"]) { return .signedIn }
        let entry = selectedRoute(root: root)
        guard let envKey = entry?["envKey"] as? String, !envKey.isEmpty else { return .unknown }
        if nonempty((root["env"] as? [String: Any])?[envKey]) { return .signedIn }
        for line in dotenv.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let name = parts.first.map { $0.hasPrefix("export ") ? String($0.dropFirst(7)).trimmingCharacters(in: .whitespaces) : $0 }
            if parts.count == 2, name == envKey,
               !parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'")).isEmpty { return .signedIn }
        }
        // The key may live in the shell environment Fleet cannot see; do not claim a sign-out.
        return .unknown
    }

    static func decode(_ data: Data, now: Date, subscription: Bool = false) -> LocalProviderAuth {
        let decoder = JSONDecoder()
        let credentials: Credentials
        if subscription {
            struct Subscription: Decodable {
                let baseUrl: String
                let clientId: String
                let tokens: Credentials?
            }
            guard let login = try? decoder.decode(Subscription.self, from: data),
                  login.baseUrl == "https://auth.qwen.ai", login.clientId == "qwen-code-cli" else { return .unknown }
            guard let tokens = login.tokens else { return .signedOut }
            credentials = tokens
        } else {
            guard let tokens = try? decoder.decode(Credentials.self, from: data) else { return .unknown }
            credentials = tokens
        }
        func nonempty(_ value: String?) -> Bool {
            !(value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        if nonempty(credentials.refresh_token) { return .signedIn }
        guard nonempty(credentials.access_token) else { return .signedOut }
        if let expiry = credentials.expiresAt ?? credentials.expiry_date, expiry <= now.timeIntervalSince1970 * 1000 {
            return .signedOut
        }
        return .signedIn
    }
}

// The semaphore provides exclusive handoff from the output reader to its caller.
private final class CommandOutputDrain: @unchecked Sendable {
    var data = Data()
}
