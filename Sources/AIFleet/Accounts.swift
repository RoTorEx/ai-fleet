import AppKit
import Combine
import Foundation
import CryptoKit

struct ProviderAccountIdentity: Codable, Equatable {
    let email: String?
    let organizationID: String?
    let organizationName: String?
    let subscriptionType: String?
    var providerUserID: String? = nil

    var planLabel: String? {
        guard let type = subscriptionType, !type.isEmpty else { return nil }
        switch type.lowercased() {
        case "plus": return "Plus"
        case "business": return "Business"
        case "pro": return "Pro"
        case "max": return "Max"
        case "team": return "Team"
        case "enterprise": return "Enterprise"
        case "free": return "Free"
        default: return type
        }
    }

    var caption: String {
        [email, organizationName, planLabel].compactMap { value in
            guard let value, !value.isEmpty else { return nil }
            return value
        }.joined(separator: " · ")
    }

    var scope: String? {
        guard let email, !email.isEmpty, let organizationID, !organizationID.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data((email.lowercased() + "\n" + organizationID).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

struct ProviderConnection: Codable, Identifiable, Equatable {
    let id: String
    let providerID: String
    var configDirectory: String?
    // Metadata association only; never an independent credential store.
    var globalAssociation: Bool? = nil
    var verifiedIdentity: ConnectionIdentity? = nil

    var isNativeDefault: Bool { configDirectory == nil && globalAssociation != true }
    var statusID: String { isNativeDefault ? providerID : "\(providerID):\(id)" }
    static func global(_ providerID: String) -> ProviderConnection {
        ProviderConnection(id: providerID, providerID: providerID, configDirectory: nil)
    }
    var claudeProfile: ClaudeProfile {
        ClaudeProfile(id: configDirectory == nil ? ClaudeProfile.defaultID : id,
                      name: "Claude", configDirectory: configDirectory)
    }
    var selector: String {
        switch providerID {
        case "claude": return "CLAUDE_CONFIG_DIR"
        case "codex": return "CODEX_HOME"
        case "kimi": return "KIMI_CODE_HOME"
        case "qwen": return "QWEN_HOME"
        case "grok": return "GROK_HOME"
        default: return ""
        }
    }
    var overrideKeys: [String] {
        switch providerID {
        case "claude": return ClaudeProfile.authOverrideKeys
        case "codex": return [selector, "CODEX_SQLITE_HOME", "OPENAI_API_KEY", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN"]
        case "kimi": return [selector, "KIMI_SHARE_DIR", "KIMI_API_KEY", "KIMI_BASE_URL", "KIMI_MODEL_NAME"]
        case "qwen": return [selector, "QWEN_RUNTIME_DIR", "QWEN_API_KEY", "OPENAI_API_KEY", "OPENAI_BASE_URL"]
        case "grok": return [selector, "XAI_API_KEY"]
        case AntigravityProfile.providerID:
            return ["GEMINI_API_KEY", "AGY_ADC_AUTH", "GOOGLE_APPLICATION_CREDENTIALS", AntigravityProfile.fileStorageKey]
        default: return []
        }
    }
    func credentialURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let directory = configDirectory.map { URL(fileURLWithPath: $0) }
        switch providerID {
        case "codex": return (directory ?? home.appendingPathComponent(".codex")).appendingPathComponent("auth.json")
        case "kimi":
            let root = directory ?? home.appendingPathComponent(".kimi-code")
            return root.appendingPathComponent(KimiCodeEnvironment(root: root).credentialFile)
        case "qwen": return (directory ?? home.appendingPathComponent(".qwen")).appendingPathComponent("oauth_creds.json")
        case "grok": return (directory ?? home.appendingPathComponent(".grok")).appendingPathComponent("auth.json")
        default: return nil
        }
    }
    func status(from source: ProviderStatus) -> ProviderStatus {
        ProviderStatus(id: statusID, name: ProviderCatalog.definition(for: providerID)?.name ?? providerID,
                       state: source.state, detail: source.detail, lastUpdated: source.lastUpdated,
                       remainingPercent: source.remainingPercent, windowLabel: source.windowLabel,
                       resetAt: source.resetAt, limitWindows: source.limitWindows, resetCredits: source.resetCredits, providerID: providerID,
                       account: source.account,
                       notificationScope: "\(statusID).\(source.account?.scope ?? "unidentified")",
                       quotaNotice: source.quotaNotice, authentication: source.authentication, quotaState: source.quotaState, quotaFailure: source.quotaFailure)
    }
}

struct FleetAccount: Codable, Identifiable, Equatable {
    let id: String
    /// Position among labeled accounts: α is first. Reordering and removal renumber it.
    fileprivate(set) var badgeIndex: Int
    var name: String
    var email: String
    var connections: [ProviderConnection]

    init(id: String, badgeIndex: Int, name: String, email: String, connections: [ProviderConnection]) {
        self.id = id; self.badgeIndex = badgeIndex; self.name = name; self.email = email; self.connections = connections
    }

    static let defaultID = "default"
    static func isValidID(_ id: String) -> Bool {
        id == defaultID || UUID(uuidString: id) != nil
    }

    static let current = FleetAccount(id: defaultID, badgeIndex: -1, name: "Default", email: "",
        connections: ProviderCatalog.all.filter { !$0.executableNames.isEmpty }.map { ProviderConnection.global($0.id) })
    var badge: String {
        guard badgeIndex >= 0 else { return "" }
        let alphabet = Array("αβγδεζηθικλμνξοπρστυφχψω").map(String.init)
        return badgeIndex < alphabet.count ? alphabet[max(0, badgeIndex)] : "α\(badgeIndex + 1)"
    }
    func connection(for providerID: String) -> ProviderConnection? {
        connections.first { $0.providerID == providerID }
    }
    func tooltip(for connection: ProviderConnection, status: ProviderStatus?) -> String {
        let providerEmail = status?.account?.email?.trimmingCharacters(in: .whitespacesAndNewlines)
        return [providerEmail.flatMap { $0.isEmpty ? nil : $0 } ?? email, status?.account?.planLabel ?? ""]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

@MainActor
final class AccountStore: ObservableObject {
    static let shared = AccountStore()
    @Published private(set) var accounts: [FleetAccount]
    @Published var launchError: String?
    @Published private(set) var launchProviderID: String?
    @Published private(set) var launchAccountID: String?
    @Published private(set) var signingInProviderID: String?
    private var nativeLogin: LocalCommandCancellation?

    func cancelProviderSignIn() {
        nativeLogin?.cancel()
    }
    private let defaults: UserDefaults
    private let home: URL
    private var nextBadge: Int
    private var dismissedNativeProviders: Set<String> {
        get { Set(defaults.stringArray(forKey: "accounts.dismissedNativeProviders") ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: "accounts.dismissedNativeProviders") }
    }
    private var dismissedImports: Set<String> {
        get { Set(defaults.stringArray(forKey: "accounts.dismissedImports") ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: "accounts.dismissedImports") }
    }
    private func importKey(_ provider: String, _ email: String) -> String {
        provider + ":" + ConnectionIdentity.normalize(email)
    }
    private func suppressImport(_ provider: String, email: String) {
        guard ["codex", "claude", "antigravity"].contains(provider) else { return }
        var keys = dismissedImports; keys.insert(importKey(provider, email)); dismissedImports = keys
    }
    func importNative(_ status: ProviderStatus) {
        guard let identity = ConnectionIdentity(status: status) else { return }
        var keys = dismissedImports; keys.remove(importKey(status.providerID, identity.email)); dismissedImports = keys
        _ = globalAccount(for: status, restoringNative: true)
    }

    init(defaults: UserDefaults = .standard, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.defaults = defaults
        home = homeDirectory
        let loaded = defaults.data(forKey: "fleet.accounts")
            .flatMap { try? JSONDecoder().decode([FleetAccount].self, from: $0) } ?? [FleetAccount.current]
        var ids = Set<String>()
        var connectionIDs = Set<String>()
        var values = loaded.filter { ids.insert($0.id).inserted }
        for index in values.indices {
            var providers = Set<String>()
            values[index].connections = values[index].connections.filter {
                ProviderCatalog.definition(for: $0.providerID) != nil && providers.insert($0.providerID).inserted
                    && ($0.configDirectory == nil || $0.configDirectory?.hasPrefix("/") == true)
                    && connectionIDs.insert($0.statusID).inserted
            }
        }
        // The internal fallback is storage metadata, not a user account or a Greek badge.
        if let index = values.firstIndex(where: { $0.id == FleetAccount.defaultID && $0.email.isEmpty }) {
            let account = values[index]
            values[index] = FleetAccount(id: account.id, badgeIndex: -1, name: account.name,
                                         email: account.email, connections: account.connections)
        }
        // Preserve one default connection per provider, even after damaged preferences.
        if !values.contains(where: { $0.id == FleetAccount.defaultID }) { values.insert(FleetAccount(id: "default", badgeIndex: -1, name: "Default", email: "", connections: []), at: 0) }
        let defaultIndex = values.firstIndex { $0.id == FleetAccount.defaultID }!
        let dismissedNative = Set(defaults.stringArray(forKey: "accounts.dismissedNativeProviders") ?? [])
        for provider in ProviderCatalog.all where !provider.executableNames.isEmpty && !dismissedNative.contains(provider.id)
            && !values.contains(where: { $0.connections.contains { $0.providerID == provider.id && $0.isNativeDefault } }) {
            values[defaultIndex].connections.append(ProviderConnection(id: provider.id, providerID: provider.id, configDirectory: nil))
        }
        accounts = values
        nextBadge = 0
        renumber()
    }

    var visibleAccounts: [FleetAccount] {
        accounts.filter { $0.id != FleetAccount.defaultID || !$0.email.isEmpty }
            .sorted { $0.badgeIndex < $1.badgeIndex }
    }

    func linkedAccounts(for providerID: String) -> [FleetAccount] {
        accounts.filter { $0.connection(for: providerID) != nil }
    }
    @discardableResult func add(name: String = "", email: String = "") -> FleetAccount {
        let account = FleetAccount(id: UUID().uuidString, badgeIndex: nextBadge,
                                  name: name.isEmpty ? "Account \(nextBadge + 1)" : name, email: email, connections: [])
        nextBadge += 1
        accounts.append(account)
        save()
        return account
    }
    /// Applies a new order of `visibleAccounts`; Greek letters follow the order, starting at α.
    func reorder(_ ids: [String]) {
        let order = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        for index in accounts.indices where accounts[index].badgeIndex >= 0 {
            accounts[index].badgeIndex = order[accounts[index].id] ?? ids.count + accounts[index].badgeIndex
        }
        renumber()
        save()
    }
    func moveAccounts(from source: IndexSet, to destination: Int) {
        var ids = visibleAccounts.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        reorder(ids)
    }
    func update(_ id: String, name: String, email: String) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let updatedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard accounts[index].email.isEmpty || accounts[index].connections.isEmpty || ConnectionIdentity.normalize(updatedEmail) == ConnectionIdentity.normalize(accounts[index].email) else {
            launchError = "Disconnect providers before changing this account's email. Existing logins were preserved."
            return
        }
        accounts[index].email = updatedEmail
        if accounts[index].badgeIndex < 0, !accounts[index].email.isEmpty {
            let account = accounts[index]
            accounts[index] = FleetAccount(id: account.id, badgeIndex: nextBadge, name: account.name,
                                           email: account.email, connections: account.connections)
            nextBadge += 1
        }
        renumber()
        save()
    }
    @discardableResult
    func confirmIdentity(_ identity: ConnectionIdentity, provider: String, accountID: String) -> Bool {
        guard !identity.email.isEmpty, let index = accounts.firstIndex(where: { $0.id == accountID }),
              let connection = accounts[index].connections.firstIndex(where: { $0.providerID == provider }),
              accounts[index].email.isEmpty || ConnectionIdentity.normalize(accounts[index].email) == identity.email,
              accounts[index].connections[connection].verifiedIdentity.map({ $0.matches(identity) }) != false else { return false }
        accounts[index].email = identity.email
        accounts[index].connections[connection].verifiedIdentity = identity
        save()
        return true
    }

    func attachGlobal(_ providerID: String, to accountID: String) {
        guard ProviderCatalog.definition(for: providerID) != nil,
              let index = accounts.firstIndex(where: { $0.id == accountID }),
              accounts[index].connection(for: providerID) == nil else { return }
        if dismissedNativeProviders.contains(providerID) {
            var hidden = dismissedNativeProviders; hidden.remove(providerID); dismissedNativeProviders = hidden
            accounts[index].connections.append(.global(providerID))
        } else {
            accounts[index].connections.append(ProviderConnection(id: UUID().uuidString, providerID: providerID,
                                                                  configDirectory: nil, globalAssociation: true))
        }
        save()
    }

    // Observed native identity, not a requested target or a stored manual selection.
    // Duplicate email labels are ambiguous; do not attribute quota to either badge.
    func globalAccount(for status: ProviderStatus, restoringNative: Bool = false) -> String? {
        guard restoringNative || !dismissedNativeProviders.contains(status.providerID) else { return nil }
        if ["codex", "claude", "antigravity"].contains(status.providerID) {
            guard let identity = ConnectionIdentity(status: status),
                  !dismissedImports.contains(importKey(status.providerID, identity.email)) else { return nil }
            let matches = accounts.filter { ConnectionIdentity.normalize($0.email) == identity.email }
            guard matches.count <= 1 else { return nil }
            let account = matches.first ?? add(name: identity.email, email: identity.email)
            if let existing = account.connection(for: status.providerID)?.verifiedIdentity,
               !existing.matches(identity) { return nil }
            attachGlobal(status.providerID, to: account.id)
            if let index = accounts.firstIndex(where: { $0.id == account.id }),
               let connection = accounts[index].connections.firstIndex(where: { $0.providerID == status.providerID }) {
                accounts[index].connections[connection].verifiedIdentity = identity
                save()
            }
            return account.id
        }
        let email = status.account?.email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if email.isEmpty {
            let native = accounts.first { $0.connection(for: status.providerID)?.isNativeDefault == true }
            if status.providerID == ProviderCatalog.qwen.id, native?.badge.isEmpty ?? true {
                // Qwen has one native login. A single explicit link supplies its Fleet label.
                let linked = visibleAccounts.filter { account in
                    guard let connection = account.connection(for: status.providerID) else { return false }
                    return connection.globalAssociation == true && connection.configDirectory == nil
                }
                if linked.count == 1 { return linked.first?.id }
            }
            return native?.id
        }
        let matches = accounts.filter { $0.email.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(email) == .orderedSame }
        guard matches.count <= 1 else { return nil }
        if let match = matches.first {
            attachGlobal(status.providerID, to: match.id)
            return match.id
        }
        guard status.authentication == .signedIn else { return nil }
        let discovered = add(name: email, email: email)
        attachGlobal(status.providerID, to: discovered.id)
        return discovered.id
    }

    func signInGlobally(_ providerID: String, accountID: String? = nil) {
        guard StatusService.shared.signingOutProvider == nil, signingInProviderID == nil else { return }
        launchProviderID = providerID
        launchAccountID = accountID
        guard let provider = ProviderCatalog.definition(for: providerID),
              let executable = ProviderCatalog.executableURL(for: provider) else {
            launchError = "Provider CLI is not installed."
            return
        }
        launchError = nil
        guard providerID == "grok" else {
            launchError = "Complete login in the provider CLI, then refresh AI Fleet. No terminal was opened."
            return
        }
        let cancellation = LocalCommandCancellation()
        nativeLogin = cancellation
        signingInProviderID = providerID
        Task {
            let arguments = ProviderCatalog.loginArguments(for: providerID)
            let result = await Task.detached(priority: .userInitiated) {
                LocalCommandReader.read(executableURL: executable, arguments: arguments, timeout: 600,
                                        environment: ProcessInfo.processInfo.environment, cancellation: cancellation)
            }.value
            self.nativeLogin = nil
            self.signingInProviderID = nil
            if !cancellation.isCancelled, result?.exitCode != 0 {
                self.launchError = "Login did not complete. Check the provider's browser login."
            }
            StatusService.shared.refresh()
        }
    }

    func detach(_ providerID: String, from accountID: String) {
        guard let index = accounts.firstIndex(where: { $0.id == accountID }),
              let connection = accounts[index].connection(for: providerID) else { return }
        if connection.isNativeDefault {
            var hidden = dismissedNativeProviders; hidden.insert(providerID); dismissedNativeProviders = hidden
        }
        suppressImport(providerID, email: accounts[index].email)
        accounts[index].connections.removeAll { $0.providerID == providerID }
        save()
    }

    func remove(_ id: String) {
        guard let account = accounts.first(where: { $0.id == id }) else { return }
        if id == FleetAccount.defaultID {
            guard !account.email.isEmpty, let index = accounts.firstIndex(where: { $0.id == id }) else { return }
            for connection in account.connections { suppressImport(connection.providerID, email: account.email) }
            accounts[index] = FleetAccount(id: FleetAccount.defaultID, badgeIndex: -1, name: "Default", email: "",
                connections: account.connections.filter { $0.isNativeDefault })
            renumber()
            save()
            return
        }
        for connection in account.connections {
            let email = account.email.isEmpty ? connection.verifiedIdentity?.email ?? "" : account.email
            suppressImport(connection.providerID, email: email)
        }
        let defaultsToKeep = account.connections.filter { $0.isNativeDefault }
        accounts.removeAll { $0.id == id }
        for connection in defaultsToKeep {
            let provider = connection.providerID
            if accounts.contains(where: { $0.connection(for: provider)?.isNativeDefault == true }) { continue }
            if let index = accounts.firstIndex(where: {
                $0.id == FleetAccount.defaultID && $0.email.isEmpty && $0.connection(for: provider) == nil
            }) {
                accounts[index].connections.append(connection)
            } else {
                var dismissed = dismissedNativeProviders
                dismissed.insert(provider)
                dismissedNativeProviders = dismissed
            }
        }
        renumber()
        save()
    }
    /// Closes gaps so labeled accounts read α, β, γ… in their current order.
    private func renumber() {
        let ordered = accounts.indices.filter { accounts[$0].badgeIndex >= 0 }
            .sorted { accounts[$0].badgeIndex < accounts[$1].badgeIndex }
        for (position, index) in ordered.enumerated() { accounts[index].badgeIndex = position }
        nextBadge = ordered.count
    }
    private func save() {
        defaults.set(try? JSONEncoder().encode(accounts), forKey: "fleet.accounts")
        defaults.set(nextBadge, forKey: "fleet.nextBadge")
    }
}

enum CodexProfileIdentity {
    // JWT claims are local display hints, not authorization or verified identity.
    static func read(auth: [String: Any], accountID: String?) -> ProviderAccountIdentity? {
        let tokens = auth["tokens"] as? [String: Any]
        guard let token = tokens?["id_token"] as? String ?? auth["id_token"] as? String,
              let payload = token.split(separator: ".", omittingEmptySubsequences: false).dropFirst().first else { return nil }
        var base64 = String(payload).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64),
              let claims = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let details = claims["https://api.openai.com/auth"] as? [String: Any]
        let profile = claims["https://api.openai.com/profile"] as? [String: Any]
        return ProviderAccountIdentity(email: claims["email"] as? String ?? profile?["email"] as? String,
                                       organizationID: accountID ?? details?["chatgpt_account_id"] as? String,
                                       organizationName: nil, subscriptionType: details?["chatgpt_plan_type"] as? String)
    }
}
