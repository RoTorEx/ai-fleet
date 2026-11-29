import CryptoKit
import Foundation

/// Claude Code renews its short-lived access token only while it runs with that account, so a
/// saved account nobody uses drops out of quota monitoring a few hours after its last session.
/// Fleet renews such a token the way Claude Code does: under Claude Code's own refresh lock, with
/// the same request, written back to the same credential store. Running sessions re-read the
/// store before they renew, so they pick up the new token instead of the rotated-out one.
enum ClaudeTokenRefresh {
    enum Outcome: Equatable { case refreshed, notNeeded, busy, rejected, failed }

    static let tokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    /// `security -i` reads one command line; Claude Code itself falls back to argv beyond this,
    /// which would expose the secret in the process list, so Fleet gives up instead.
    static let interactiveLineLimit = 4000
    /// One attempt per account at a time: a failed renewal waits for the next quota cycle.
    static let retryInterval: TimeInterval = 5 * 60
    /// Room for a longer token pair when checking that the renewed item still fits one line.
    static let growthAllowance = 1024
    static let deadTokensKey = "claude.tokenRefresh.rejected"

    /// Where Claude Code keeps this profile's credentials: the store the quota reader used.
    struct Store {
        let directory: URL
        let keychainService: String?

        static func of(_ profile: ClaudeProfile, source: ClaudeQuotaCredential.Resolution.Source?) -> Store? {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let directory = profile.configDirectory.map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".claude")
            switch source {
            case .file: return Store(directory: directory, keychainService: nil)
            case .keychain: return Store(directory: directory, keychainService: profile.keychainService)
            case nil: return nil
            }
        }

        var file: URL { directory.appendingPathComponent(".credentials.json") }
        var lock: URL { directory.appendingPathComponent(".oauth_refresh.lock") }
        /// Older Claude Code versions lock `<config dir>.lock`; current ones take both.
        var legacyLock: URL { URL(fileURLWithPath: directory.resolvingSymlinksInPath().path + ".lock") }
    }

    private actor Attempts {
        var last: [String: Date] = [:]
        var running: [UUID: Task<Outcome, Never>] = [:]

        func begin(_ key: String, now: Date) -> Bool {
            if let previous = last[key], now.timeIntervalSince(previous) < ClaudeTokenRefresh.retryInterval { return false }
            last[key] = now
            return true
        }

        func track(_ id: UUID, _ task: Task<Outcome, Never>) { running[id] = task }
        func finish(_ id: UUID) { running.removeValue(forKey: id) }
        func all() -> [Task<Outcome, Never>] { Array(running.values) }
    }

    private static let attempts = Attempts()
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    /// Renews the expired token in `source`. The exchange runs detached: once Claude has accepted
    /// a refresh token, cancelling the caller must not drop the replacement before it is saved.
    static func refresh(_ profile: ClaudeProfile, source: ClaudeQuotaCredential.Resolution.Source?,
                        defaults: UserDefaults = .standard, now: Date = Date()) async -> Outcome {
        guard let store = Store.of(profile, source: source) else { return .failed }
        guard await attempts.begin(store.directory.path + "\n" + (store.keychainService ?? "file"), now: now) else { return .busy }
        let id = UUID()
        let task = Task.detached(priority: .utility) { await perform(store, defaults: defaults, now: now) }
        await attempts.track(id, task)
        let outcome = await task.value
        await attempts.finish(id)
        return outcome
    }

    /// Account sign-in and sign-out wait for any exchange already submitted.
    static func waitForRunning() async {
        for task in await attempts.all() { _ = await task.value }
    }

    private static func perform(_ store: Store, defaults: UserDefaults, now: Date) async -> Outcome {
        guard let raw = read(store), let oauth = oauthObject(raw), oauth["refreshToken"] as? String != nil,
              let accessToken = oauth["accessToken"] as? String else { return .failed }
        guard isExpired(oauth, now: now) else { return .notNeeded }
        // Everything that could stop the save is checked before a refresh token is spent.
        guard canWrite(raw, to: store) else { return .failed }
        guard let lease = Lease(store) else { return .busy }
        defer { lease.release() }
        // Another process may have renewed it while Fleet waited for the lock.
        guard let current = read(store), let currentOAuth = oauthObject(current),
              let submitted = currentOAuth["refreshToken"] as? String, !submitted.isEmpty else { return .failed }
        if currentOAuth["accessToken"] as? String != accessToken || !isExpired(currentOAuth, now: now) { return .notNeeded }
        if isDead(submitted, defaults: defaults) { return .rejected }

        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = requestBody(currentOAuth)
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return .failed }
        guard http.statusCode == 200 else {
            if isRejection(status: http.statusCode, data: data) {
                markDead(submitted, defaults: defaults)
                return .rejected
            }
            return .failed
        }
        // Save only while Fleet still holds the lock and the item still carries the exchanged
        // token; the reply merges into the latest record so fields written meanwhile survive.
        guard lease.isOwned(), let latest = read(store), oauthObject(latest)?["refreshToken"] as? String == submitted,
              let updated = updatedCredentials(latest, response: data, now: Date()),
              write(updated, to: store), read(store) == updated else { return .failed }
        return .refreshed
    }

    static func canWrite(_ raw: Data, to store: Store) -> Bool {
        guard let service = store.keychainService else {
            var info = stat()
            return lstat(store.file.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
                && FileManager.default.isWritableFile(atPath: store.file.path)
                && FileManager.default.isWritableFile(atPath: store.directory.path)
        }
        guard let account = keychainAccount(service) else { return false }
        return keychainCommand(account: account, service: service, secret: raw + Data(count: growthAllowance)) != nil
    }

    static func fingerprint(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Rejected refresh tokens are remembered across restarts by fingerprint only.
    static func isDead(_ token: String, defaults: UserDefaults) -> Bool {
        (defaults.stringArray(forKey: deadTokensKey) ?? []).contains(fingerprint(token))
    }

    static func markDead(_ token: String, defaults: UserDefaults) {
        let list = (defaults.stringArray(forKey: deadTokensKey) ?? []).filter { $0 != fingerprint(token) }
        defaults.set(Array((list + [fingerprint(token)]).suffix(32)), forKey: deadTokensKey)
    }

    static func isExpired(_ oauth: [String: Any], now: Date) -> Bool {
        guard let expires = (oauth["expiresAt"] as? NSNumber)?.doubleValue else { return false }
        return expires / 1000 <= now.timeIntervalSince1970 + 60
    }

    static func oauthObject(_ raw: Data) -> [String: Any]? {
        ((try? JSONSerialization.jsonObject(with: raw)) as? [String: Any])?["claudeAiOauth"] as? [String: Any]
    }

    static func requestBody(_ oauth: [String: Any]) -> Data? {
        var body: [String: String] = ["grant_type": "refresh_token",
                                      "refresh_token": oauth["refreshToken"] as? String ?? "",
                                      "client_id": clientID]
        if let scopes = oauth["scopes"] as? [String], !scopes.isEmpty { body["scope"] = scopes.joined(separator: " ") }
        return try? JSONSerialization.data(withJSONObject: body)
    }

    /// `invalid_grant` means the saved refresh token is gone; only a new sign-in helps.
    static func isRejection(status: Int, data: Data) -> Bool {
        guard status == 400 || status == 401 else { return false }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let error = object?["error"] as? String ?? (object?["error"] as? [String: Any])?["type"] as? String
        return error == "invalid_grant"
    }

    /// The stored item with the new tokens; every other field Claude Code keeps is preserved.
    static func updatedCredentials(_ raw: Data, response: Data, now: Date) -> Data? {
        guard var root = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
              var oauth = root["claudeAiOauth"] as? [String: Any],
              let reply = (try? JSONSerialization.jsonObject(with: response)) as? [String: Any],
              let access = reply["access_token"] as? String, !access.isEmpty,
              let expiresIn = (reply["expires_in"] as? NSNumber)?.doubleValue, expiresIn > 0 else { return nil }
        let nowMS = (now.timeIntervalSince1970 * 1000).rounded()
        oauth["accessToken"] = access
        if let refresh = reply["refresh_token"] as? String, !refresh.isEmpty { oauth["refreshToken"] = refresh }
        oauth["expiresAt"] = Int64(nowMS + expiresIn * 1000)
        if let refreshIn = (reply["refresh_token_expires_in"] as? NSNumber)?.doubleValue, refreshIn > 0 {
            oauth["refreshTokenExpiresAt"] = Int64(nowMS + refreshIn * 1000)
        }
        if let scope = reply["scope"] as? String, !scope.isEmpty {
            oauth["scopes"] = scope.split(separator: " ").map(String.init)
        }
        root["claudeAiOauth"] = oauth
        return try? JSONSerialization.data(withJSONObject: root, options: [.withoutEscapingSlashes])
    }

    /// The `security -i` line Claude Code uses: the secret travels hex-encoded on stdin, never in argv.
    static func keychainCommand(account: String, service: String, secret: Data) -> String? {
        guard ![account, service].contains(where: { $0.contains("\"") || $0.contains("\\") || $0.contains(where: \.isNewline) })
        else { return nil }
        let hex = secret.map { String(format: "%02x", $0) }.joined()
        let line = "add-generic-password -U -a \"\(account)\" -s \"\(service)\" -X \"\(hex)\"\n"
        return line.utf8.count <= interactiveLineLimit ? line : nil
    }

    // MARK: Store access

    static func read(_ store: Store) -> Data? {
        guard let service = store.keychainService else { return try? Data(contentsOf: store.file) }
        guard let result = LocalCommandReader.read(executableURL: URL(fileURLWithPath: "/usr/bin/security"),
                                                   arguments: ["find-generic-password", "-s", service, "-w"]),
              result.exitCode == 0 else { return nil }
        var data = result.data
        while data.last == 0x0A { data.removeLast() }
        return data
    }

    static func keychainAccount(_ service: String) -> String? {
        guard let result = LocalCommandReader.read(executableURL: URL(fileURLWithPath: "/usr/bin/security"),
                                                   arguments: ["find-generic-password", "-s", service]),
              result.exitCode == 0, let text = String(data: result.data, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("\"acct\"<blob>=\""), trimmed.hasSuffix("\"") else { continue }
            return String(trimmed.dropFirst("\"acct\"<blob>=\"".count).dropLast())
        }
        return nil
    }

    /// Updates an existing item only: a login removed meanwhile is never recreated.
    private static func write(_ data: Data, to store: Store) -> Bool {
        guard let service = store.keychainService else {
            var info = stat()
            guard lstat(store.file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
            do {
                try CodexTerminalLaunch.atomicWrite(data, to: store.file, mode: 0o600)
                return true
            } catch { return false }
        }
        guard let account = keychainAccount(service),
              let command = keychainCommand(account: account, service: service, secret: data) else { return false }
        let process = Process()
        let input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["-i"]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        input.fileHandleForWriting.write(Data(command.utf8))
        try? input.fileHandleForWriting.close()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async { process.waitUntilExit(); done.signal() }
        guard done.wait(timeout: .now() + 10) == .success else {
            process.terminate()
            return false
        }
        return process.terminationStatus == 0
    }

    /// Claude Code's refresh locks are proper-lockfile directories: held while their mtime is
    /// refreshed every few seconds, stale after 60 s. Fleet takes both, keeps them fresh while it
    /// works, never takes over a held one, and removes them only while they are still its own.
    final class Lease {
        static let heartbeat: TimeInterval = 5
        private let paths: [URL]
        private var stamp = Date()
        private let queue = DispatchQueue(label: "ai-fleet.claude-refresh-lease")
        private var timer: DispatchSourceTimer?

        init?(_ store: Store) {
            let manager = FileManager.default
            guard (try? manager.createDirectory(at: store.lock, withIntermediateDirectories: false)) != nil else { return nil }
            guard (try? manager.createDirectory(at: store.legacyLock, withIntermediateDirectories: false)) != nil else {
                try? manager.removeItem(at: store.lock)
                return nil
            }
            paths = [store.lock, store.legacyLock]
            touch()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.heartbeat, repeating: Self.heartbeat)
            timer.setEventHandler { [weak self] in self?.touch() }
            timer.resume()
            self.timer = timer
        }

        private func touch() {
            let now = Date()
            guard owned(at: stamp) else { return }
            for path in paths { try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: path.path) }
            stamp = now
        }

        private func owned(at stamp: Date) -> Bool {
            paths.allSatisfy { path in
                guard let date = (try? FileManager.default.attributesOfItem(atPath: path.path))?[.modificationDate] as? Date else {
                    return false
                }
                return abs(date.timeIntervalSince(stamp)) < 1
            }
        }

        /// False once another process reclaimed either lock (after a sleep, for example).
        func isOwned() -> Bool { queue.sync { owned(at: stamp) } }

        func release() {
            queue.sync {
                timer?.cancel()
                timer = nil
                guard owned(at: stamp) else { return }
                for path in paths.reversed() { try? FileManager.default.removeItem(at: path) }
            }
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
