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

    /// Where Claude Code keeps this profile's credentials.
    struct Store {
        let directory: URL
        let keychainService: String?

        static func of(_ profile: ClaudeProfile) -> Store {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let directory = profile.configDirectory.map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".claude")
            let file = directory.appendingPathComponent(".credentials.json")
            return Store(directory: directory,
                         keychainService: FileManager.default.fileExists(atPath: file.path) ? nil : profile.keychainService)
        }

        var file: URL { directory.appendingPathComponent(".credentials.json") }
        var lock: URL { directory.appendingPathComponent(".oauth_refresh.lock") }
        /// Older Claude Code versions lock `<config dir>.lock`; current ones take both.
        var legacyLock: URL { URL(fileURLWithPath: directory.resolvingSymlinksInPath().path + ".lock") }
    }

    private actor Attempts {
        var last: [String: Date] = [:]
        var dead: Set<SHA256.Digest> = []

        func begin(_ key: String, refreshToken: String, now: Date) -> Bool {
            if dead.contains(SHA256.hash(data: Data(refreshToken.utf8))) { return false }
            if let previous = last[key], now.timeIntervalSince(previous) < ClaudeTokenRefresh.retryInterval { return false }
            last[key] = now
            return true
        }

        func reject(_ refreshToken: String) { dead.insert(SHA256.hash(data: Data(refreshToken.utf8))) }
    }

    private static let attempts = Attempts()
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    static func refresh(_ profile: ClaudeProfile, now: Date = Date()) async -> Outcome {
        let store = Store.of(profile)
        guard let raw = read(store), let oauth = oauthObject(raw), let refreshToken = oauth["refreshToken"] as? String,
              !refreshToken.isEmpty, let accessToken = oauth["accessToken"] as? String else { return .failed }
        guard isExpired(oauth, now: now) else { return .notNeeded }
        guard await attempts.begin(store.directory.path, refreshToken: refreshToken, now: now) else { return .busy }
        guard let release = acquireLock(store) else { return .busy }
        defer { release() }
        // Another process may have renewed it while Fleet waited for the lock.
        guard let current = read(store), let currentOAuth = oauthObject(current) else { return .failed }
        if currentOAuth["accessToken"] as? String != accessToken || !isExpired(currentOAuth, now: now) { return .notNeeded }

        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = requestBody(currentOAuth)
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return .failed }
        guard http.statusCode == 200 else {
            if isRejection(status: http.statusCode, data: data) {
                await attempts.reject(refreshToken)
                return .rejected
            }
            return .failed
        }
        guard let updated = updatedCredentials(current, response: data, now: Date()), write(updated, to: store),
              let saved = read(store), saved == updated else { return .failed }
        return .refreshed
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

    private static func keychainAccount(_ service: String) -> String? {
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

    private static func write(_ data: Data, to store: Store) -> Bool {
        guard let service = store.keychainService else {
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

    /// Claude Code's locks are directories (proper-lockfile). Fleet never takes over a held
    /// lock, even a stale one: Claude Code recovers stale locks itself.
    static func acquireLock(_ store: Store) -> (() -> Void)? {
        let manager = FileManager.default
        guard (try? manager.createDirectory(at: store.lock, withIntermediateDirectories: false)) != nil else { return nil }
        guard (try? manager.createDirectory(at: store.legacyLock, withIntermediateDirectories: false)) != nil else {
            try? manager.removeItem(at: store.lock)
            return nil
        }
        return {
            try? manager.removeItem(at: store.legacyLock)
            try? manager.removeItem(at: store.lock)
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
