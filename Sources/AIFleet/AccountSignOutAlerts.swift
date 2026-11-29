import CryptoKit
import Foundation

/// Identifies the credential source even when a signed-out result has no account identity.
struct AccountLoginScope {
    let provider: String
    var directory: String? = nil

    var key: String {
        guard let directory else { return provider + ".native" }
        let path = URL(fileURLWithPath: directory).standardizedFileURL.path
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return provider + "." + digest
    }
}

/// The CLI shim can record explicit intent before exec preserves native command behavior.
struct TerminalSignOutIntent: Codable {
    let id: UUID
    let date: Date
    let pid: Int32
    let started: String

    var isRunning: Bool { CodexProcessControl.startIdentity(pid) == started }

    private static func file(for scope: AccountLoginScope, home: URL) -> URL {
        CodexTerminalLaunch.support(home: home).appendingPathComponent("SignOutIntents/" + scope.key + ".json")
    }

    static func read(for scope: AccountLoginScope, home: URL) -> Self? {
        let url = file(for: scope, home: home)
        guard FileManager.default.fileExists(atPath: url.path), (try? CodexTerminalLaunch.checkPath(url)) != nil,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func record(for scope: AccountLoginScope, home: URL, pid: Int32 = getpid()) {
        guard let started = CodexProcessControl.startIdentity(pid) else { return }
        let intent = Self(id: UUID(), date: Date(), pid: pid, started: started)
        guard let data = try? JSONEncoder().encode(intent) else { return }
        try? CodexTerminalLaunch.atomicWrite(data, to: file(for: scope, home: home), mode: 0o600)
    }

    static func isLogout(_ arguments: [String], command: String?) -> Bool {
        command == "logout" && !arguments.contains(where: { ["--help", "-h", "--version", "-V", "-v"].contains($0) })
    }
}

struct AccountSignOutAlerts {
    struct Loss: Equatable {
        let accountID: String?
    }

    private struct Baseline: Codable, Equatable {
        /// An empty string represents a confirmed login with no labelled account.
        var accountID: String?
        var handledIntent: UUID?
    }

    let defaults: UserDefaults
    let home: URL

    private func preferencesKey(_ scope: AccountLoginScope) -> String { "notify.login." + scope.key }

    private func baseline(_ scope: AccountLoginScope) -> Baseline {
        defaults.data(forKey: preferencesKey(scope))
            .flatMap { try? JSONDecoder().decode(Baseline.self, from: $0) } ?? Baseline()
    }

    private func save(_ baseline: Baseline, for scope: AccountLoginScope) {
        defaults.set(try? JSONEncoder().encode(baseline), forKey: preferencesKey(scope))
    }

    func suppress(_ scope: AccountLoginScope) {
        var value = baseline(scope)
        guard value.accountID != nil else { return }
        value.accountID = nil
        save(value, for: scope)
    }

    func observe(_ status: ProviderStatus, scope: AccountLoginScope, accountID: String?, polledAt: Date) -> Loss? {
        let signedIn = status.authentication == .signedIn
        let signedOut = status.authentication == .signInRequired && status.quotaFailureReason == .signInRequired
        guard signedIn || signedOut else { return nil }
        let previous = baseline(scope)
        var value = previous
        if let intent = TerminalSignOutIntent.read(for: scope, home: home), value.handledIntent != intent.id {
            // Discard observations in flight around a manual logout. The next
            // definitive login sample can arm a new alert.
            guard polledAt >= intent.date, !intent.isRunning else { return nil }
            value.accountID = nil
            value.handledIntent = intent.id
            save(value, for: scope)
            return nil
        }
        let loss = signedOut ? value.accountID.map { Loss(accountID: $0.isEmpty ? nil : $0) } : nil
        value.accountID = signedIn ? accountID ?? "" : nil
        if value != previous { save(value, for: scope) }
        return loss
    }
}
