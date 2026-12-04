import Foundation
import Darwin

enum ProviderFile {
    static func read(_ url: URL, limit: Int = 1_048_576) -> Data? {
        guard url.isFileURL, limit >= 0 else { return nil }
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size >= 0, info.st_size <= limit else { return nil }
        var result = Data()
        do {
            while let chunk = try file.read(upToCount: min(65_535, limit - result.count) + 1), !chunk.isEmpty {
                guard chunk.count <= limit - result.count else { return nil }
                result.append(chunk)
            }
            return result
        } catch { return nil }
    }

    static func text(_ url: URL, limit: Int = 1_048_576) -> String? {
        read(url, limit: limit).flatMap { String(data: $0, encoding: .utf8) }
    }
}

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
    private static let maximumOutput = 2 * 1_048_576
    private static let maximumError = 65_536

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
        // Drain while the child runs: a full pipe must not prevent process exit.
        let drain = CommandOutputDrain(output.fileHandleForReading, limit: maximumOutput, overflow: wake)
        let errorDrain = errorOutput.flatMap { CommandOutputDrain($0.fileHandleForReading, limit: maximumError) }
        defer {
            drain?.stop()
            errorDrain?.stop()
            cancellation?.finished()
        }
        guard let drain, errorOutput == nil || errorDrain != nil else {
            reap(process, exited: exited)
            return nil
        }
        let completed = wake.wait(timeout: .now() + timeout) == .success
        guard completed, exited.wait(timeout: .now()) == .success, cancellation?.isCancelled != true else {
            reap(process, exited: exited)
            return nil
        }
        let deadline = DispatchTime.now() + 1
        guard let data = drain.result(by: deadline), cancellation?.isCancelled != true else { return nil }
        if let errorDrain {
            guard let error = errorDrain.result(by: deadline) else { return nil }
            return (data, error, process.terminationStatus)
        }
        return (data, Data(), process.terminationStatus)
    }

    private static func reap(_ process: Process, exited: DispatchSemaphore) {
        guard process.isRunning else { return }
        process.terminate()
        if exited.wait(timeout: .now() + 0.2) == .timedOut, process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            _ = exited.wait(timeout: .now() + 0.2)
        }
    }
}

enum GrokAuthReader {
    // The CLI's cache format is private, so any non-empty object counts as a local login.
    static func read(_ url: URL) -> LocalProviderAuth {
        snapshot(url).auth
    }

    static func snapshot(_ url: URL) -> (auth: LocalProviderAuth, entries: [String: Any]) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (.signedOut, [:]) }
        guard let data = ProviderFile.read(url),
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
            guard let data = ProviderFile.read(url) else {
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
        if let settings = ProviderFile.read(directory.appendingPathComponent("settings.json")) {
            let dotenv = ProviderFile.text(directory.appendingPathComponent(".env")) ?? ""
            if let auth = decodeSettings(settings, dotenv: dotenv) { return auth }
        }
        return read(urls: credentialFiles.map { directory.appendingPathComponent($0) }, now: now)
    }

    /// True when Qwen Code's settings in `directory` select an API-key provider. Its key lives
    /// in those settings, which only Qwen's own `/auth` should change.
    static func usesAPIKey(directory: URL) -> Bool {
        guard let settings = ProviderFile.read(directory.appendingPathComponent("settings.json")) else { return false }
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
/// Event-driven reads keep a descendant holding the pipe open from stranding a blocked reader.
private final class CommandOutputDrain: @unchecked Sendable {
    private let source: DispatchSourceRead
    private let finished = DispatchSemaphore(value: 0)
    private let limit: Int
    private let overflow: DispatchSemaphore?
    private var data = Data()
    private var failed = false

    init?(_ handle: FileHandle, limit: Int, overflow: DispatchSemaphore? = nil) {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return nil }
        self.limit = limit
        self.overflow = overflow
        let queue = DispatchQueue(label: "dev.ai-fleet.command.output", qos: .utility)
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readAvailable(fd) }
        source.setCancelHandler { [finished] in
            try? handle.close()
            finished.signal()
        }
        source.resume()
    }

    func stop() { source.cancel() }

    func result(by deadline: DispatchTime) -> Data? {
        guard finished.wait(timeout: deadline) == .success, !failed else { return nil }
        return data
    }

    private func readAvailable(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        for _ in 0..<8 {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count == 0 {
                stop()
                return
            }
            if count < 0 {
                if errno == EINTR { continue }
                if errno != EAGAIN {
                    failed = true
                    stop()
                }
                return
            }
            let room = limit - data.count
            if count > room, let overflow {
                failed = true
                overflow.signal()
                stop()
                return
            }
            data.append(contentsOf: buffer.prefix(min(count, room)))
        }
    }
}
