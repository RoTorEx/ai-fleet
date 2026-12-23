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
        /// The command that reads and writes the Keychain item; tests put a fake in its place.
        var security = URL(fileURLWithPath: "/usr/bin/security")
        /// How long one Keychain write may take before it is stopped.
        var writeTimeout: TimeInterval = 10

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

    private final class Attempts: @unchecked Sendable {
        private let lock = NSLock()
        private var last: [String: Date] = [:]
        private var running: [String: Task<Outcome, Never>] = [:]
        private var closing = false

        func start(_ key: String, now: Date, makeTask: () -> Task<Outcome, Never>) -> Task<Outcome, Never>? {
            lock.withLock {
                guard !closing, running[key] == nil else { return nil }
                if let previous = last[key], now.timeIntervalSince(previous) < ClaudeTokenRefresh.retryInterval { return nil }
                last[key] = now
                let task = makeTask()
                running[key] = task
                return task
            }
        }

        func finish(_ key: String) {
            lock.withLock { _ = running.removeValue(forKey: key) }
        }

        func all() -> [Task<Outcome, Never>] { lock.withLock { Array(running.values) } }

        func close() -> [Task<Outcome, Never>] {
            lock.withLock {
                closing = true
                return Array(running.values)
            }
        }
    }

    private static let attempts = Attempts()
    private static let session = URLSession.quotaSession(delegate: NoRedirects(), resourceTimeout: 30)

    /// The token exchange; tests replace it to count requests and script replies.
    typealias Exchange = @Sendable (URLRequest) async -> (Data, HTTPURLResponse)?
    static let liveExchange: Exchange = { request in
        guard let (data, response) = try? await session.quotaData(for: request), let http = response as? HTTPURLResponse else { return nil }
        return (data, http)
    }

    /// Renews the expired token in `source`. The exchange runs detached: once Claude has accepted
    /// a refresh token, cancelling the caller must not drop the replacement before it is saved.
    static func refresh(_ profile: ClaudeProfile, source: ClaudeQuotaCredential.Resolution.Source?,
                        defaults: UserDefaults = .standard, now: Date = Date()) async -> Outcome {
        guard let store = Store.of(profile, source: source) else { return .failed }
        let key = store.directory.path + "\n" + (store.keychainService ?? "file")
        let task = attempts.start(key, now: now) {
            Task.detached(priority: .utility) { await perform(store, defaults: defaults, now: now) }
        }
        guard let task else { return .busy }
        let outcome = await task.value
        attempts.finish(key)
        return outcome
    }

    /// Account sign-in and sign-out wait for any exchange already submitted.
    static func waitForRunning() async {
        for task in attempts.all() { _ = await task.value }
    }

    /// Quit: no new exchange starts, and a submitted one is saved before the app exits.
    static func closeAndWait() async {
        for task in attempts.close() { _ = await task.value }
    }

    static func perform(_ store: Store, defaults: UserDefaults, now: Date,
                        exchange: Exchange = liveExchange) async -> Outcome {
        guard let raw = read(store), let oauth = oauthObject(raw), oauth["refreshToken"] as? String != nil,
              let accessToken = oauth["accessToken"] as? String else { return .failed }
        guard isExpired(oauth, now: now) else { return .notNeeded }
        guard canWrite(raw, to: store) else { return .failed }
        guard let lease = Lease(store) else { return .busy }
        defer { lease.release() }
        // Another process may have renewed it while Fleet waited for the lock.
        guard let current = read(store), let currentOAuth = oauthObject(current),
              let submitted = currentOAuth["refreshToken"] as? String, !submitted.isEmpty else { return .failed }
        if currentOAuth["accessToken"] as? String != accessToken || !isExpired(currentOAuth, now: now) { return .notNeeded }
        if isDead(submitted, defaults: defaults) { return .rejected }
        // Prove the save works before a refresh token is spent: write the item back unchanged.
        // This exercises the real destination, its permissions and its size limit.
        guard write(current, to: store) == .saved, read(store) == current else { return .failed }

        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = requestBody(currentOAuth)
        guard let (data, http) = await exchange(request) else { return .failed }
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
              let updated = updatedCredentials(latest, response: data, now: Date()) else { return .failed }
        // What the store holds afterwards decides, not what the write reported: a save that
        // finished while its command was slow to end, or was stopped after it, is still a save.
        _ = write(updated, to: store)
        return read(store) == updated ? .refreshed : .failed
    }

    /// Cheap checks before taking the lock; the trial write under the lock is the real proof.
    static func canWrite(_ raw: Data, to store: Store) -> Bool {
        guard let service = store.keychainService else {
            var info = stat()
            return (try? FileSafety.checkPath(store.file)) != nil
                && lstat(store.file.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
                && FileManager.default.isWritableFile(atPath: store.file.path)
                && FileManager.default.isWritableFile(atPath: store.directory.path)
        }
        return keychainCommand(account: keychainAccount, service: service, secret: raw + Data(count: growthAllowance)) != nil
    }

    /// The account Claude Code files its Keychain item under: `$USER`, else the login name,
    /// replaced by `claude-code-user` when it has characters Claude Code does not accept.
    static var keychainAccount: String { keychainAccount(user: ProcessInfo.processInfo.environment["USER"]) }

    static func keychainAccount(user: String?) -> String {
        let name = user.flatMap { $0.isEmpty ? nil : $0 } ?? NSUserName()
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return !name.isEmpty && name.unicodeScalars.allSatisfy(allowed.contains) ? name : "claude-code-user"
    }

    static func fingerprint(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Rejected refresh tokens are remembered across restarts by fingerprint only, one key each,
    /// so concurrent rejections never overwrite one another.
    static func isDead(_ token: String, defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: deadTokensKey + "." + fingerprint(token))
    }

    static func markDead(_ token: String, defaults: UserDefaults) {
        defaults.set(true, forKey: deadTokensKey + "." + fingerprint(token))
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
        guard let service = store.keychainService else { return ProviderFile.read(store.file) }
        guard let result = LocalCommandReader.read(executableURL: store.security,
                                                   arguments: ["find-generic-password", "-a", keychainAccount, "-s", service, "-w"]),
              result.exitCode == 0 else { return nil }
        var data = result.data
        while data.last == 0x0A { data.removeLast() }
        return data
    }

    enum WriteResult: Equatable {
        /// The command ended in time and reported success.
        case saved
        /// The command reported failure, or could not run.
        case failed
        /// The command had to be stopped, so only reading the item back tells whether it saved.
        case unknown
    }

    /// Updates an existing item only: a login removed meanwhile is never recreated.
    static func write(_ data: Data, to store: Store) -> WriteResult {
        guard let service = store.keychainService else {
            var info = stat()
            guard lstat(store.file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .failed }
            do {
                try FileSafety.atomicWrite(data, to: store.file, mode: 0o600)
                return .saved
            } catch { return .failed }
        }
        // `-U` adds an item that is missing; the item is re-read under the lock just before this.
        guard let command = keychainCommand(account: keychainAccount, service: service, secret: data) else { return .failed }
        let process = Process()
        process.executableURL = store.security
        process.arguments = ["-i"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        switch BoundedProcess.run(process, input: Data(command.utf8), timeout: store.writeTimeout) {
        case .exited(0): return .saved
        case .exited, .notStarted: return .failed
        case .stopped: return .unknown
        }
    }

    /// Claude Code's refresh locks are proper-lockfile directories: held while their mtime is
    /// refreshed every few seconds, stale after 60 s. Fleet takes both, recovering a stale one
    /// the way proper-lockfile does, keeps them fresh while it works, never takes over a live one,
    /// and removes each only while it is still its own.
    final class Lease {
        static let heartbeat: TimeInterval = 5
        static let stale: TimeInterval = 60
        private let paths: [URL]
        private var stamps: [URL: Date] = [:]
        private let queue = DispatchQueue(label: "ai-fleet.claude-refresh-lease")
        private var timer: DispatchSourceTimer?

        init?(_ store: Store, now: Date = Date()) {
            paths = [store.lock, store.legacyLock]
            for path in paths {
                guard Self.take(path, now: now) else {
                    release()
                    return nil
                }
                stamps[path] = Self.mtime(path)
            }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.heartbeat, repeating: Self.heartbeat)
            timer.setEventHandler { [weak self] in self?.touch() }
            timer.resume()
            self.timer = timer
        }

        private static func take(_ path: URL, now: Date) -> Bool {
            let manager = FileManager.default
            if (try? manager.createDirectory(at: path, withIntermediateDirectories: false)) != nil { return true }
            // An abandoned lock (its holder exited) goes stale after 60 s without a heartbeat.
            guard let date = mtime(path), now.timeIntervalSince(date) > stale, rmdir(path.path) == 0 else { return false }
            return (try? manager.createDirectory(at: path, withIntermediateDirectories: false)) != nil
        }

        private static func mtime(_ path: URL) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: path.path))?[.modificationDate] as? Date
        }

        private func owns(_ path: URL) -> Bool {
            guard let stamp = stamps[path], let date = Self.mtime(path) else { return false }
            return abs(date.timeIntervalSince(stamp)) < 1
        }

        private func touch() {
            let now = Date()
            for path in paths where owns(path) {
                try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: path.path)
                stamps[path] = Self.mtime(path)
            }
        }

        /// False once another process reclaimed either lock (after a sleep, for example).
        func isOwned() -> Bool { queue.sync { paths.allSatisfy(owns) } }

        func release() {
            queue.sync {
                timer?.cancel()
                timer = nil
                for path in paths.reversed() where owns(path) { rmdir(path.path) }
                stamps.removeAll()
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
