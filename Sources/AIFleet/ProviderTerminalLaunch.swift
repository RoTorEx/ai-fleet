import Darwin
import Foundation

struct ProviderLaunchProfile: Codable, Equatable {
    let providerID: String
    let accountID: String
    var email: String
    let native: Bool
    var credentialHomeID: String? = nil
}

/// Provider adapters keep Switch semantics identical without replacing live credentials.
enum ProviderTerminalLaunch {
    enum Failure: LocalizedError {
        case missingCLI(String), invalidProfile
        var errorDescription: String? {
            switch self {
            case .missingCLI(let name): return "The native \(name) CLI is not installed or could not be found."
            case .invalidProfile: return "The selected provider account profile is invalid. Reconnect it in Settings → Accounts."
            }
        }
    }
    /// Marker of the retired 1.7.x command shims, kept to skip and remove them.
    static let marker = "# AI Fleet provider command integration v1"
    static let shellProviders = ["claude", "kimi", "qwen"]
    static let providers = shellProviders + [AntigravityProfile.providerID]
    /// Providers whose rows offer Switch. Qwen keeps its terminal launch and sign-in but has no
    /// Switch: one Qwen login is expected, and an API-key setup in settings.json is not per account.
    static let shellSwitchProviders = shellProviders.filter { $0 != "qwen" }
    static let switchProviders = shellSwitchProviders + [AntigravityProfile.providerID]
    static let defaultsKey = "terminal.providerProfiles"

    static func directory(_ profile: ProviderLaunchProfile, home: URL) throws -> URL {
        guard providers.contains(profile.providerID), FleetAccount.isValidID(profile.accountID) else {
            throw Failure.invalidProfile
        }
        guard profile.credentialHomeID == nil || UUID(uuidString: profile.credentialHomeID!) != nil else { throw Failure.invalidProfile }
        let base: URL
        if profile.native {
            base = home
        } else {
            base = CodexTerminalLaunch.support(home: home).appendingPathComponent("ProviderProfiles/\(profile.providerID)/\(profile.credentialHomeID ?? profile.accountID)")
        }
        let result: URL
        if profile.native { result = base.appendingPathComponent(nativeName(profile.providerID)) }
        else if profile.providerID == AntigravityProfile.providerID { result = base.appendingPathComponent(AntigravityProfile.dataDirectory) }
        else { result = base }
        try CodexTerminalLaunch.checkPath(result)
        return result
    }

    static func nativeName(_ providerID: String) -> String {
        ["claude": ".claude", "kimi": ".kimi-code", "qwen": ".qwen",
         AntigravityProfile.providerID: ".gemini/\(AntigravityProfile.dataDirectory)"][providerID] ?? ""
    }

    static func selectionURL(_ providerID: String, home: URL) throws -> URL {
        guard providers.contains(providerID) else { throw Failure.invalidProfile }
        return CodexTerminalLaunch.support(home: home).appendingPathComponent("ProviderLaunch/\(providerID).json")
    }

    static func read(_ providerID: String, home: URL) throws -> ProviderLaunchProfile? {
        let file = try selectionURL(providerID, home: home)
        try CodexTerminalLaunch.checkPath(file)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let profile = try JSONDecoder().decode(ProviderLaunchProfile.self, from: Data(contentsOf: file))
        guard profile.providerID == providerID else { throw Failure.invalidProfile }
        _ = try directory(profile, home: home)
        return profile
    }

    static func isShim(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return String(data: (try? handle.read(upToCount: 256)) ?? Data(), encoding: .utf8)?.contains(marker) == true
    }

    static func nativeExecutable(_ providerID: String, environment: [String: String]) -> URL? {
        guard let definition = ProviderCatalog.definition(for: providerID) else { return nil }
        let paths = (environment["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
        for path in paths {
            for name in definition.executableNames {
                let url = URL(fileURLWithPath: path).appendingPathComponent(name)
                if FileManager.default.isExecutableFile(atPath: url.path), !isShim(url) { return url }
            }
        }
        return ProviderCatalog.executableURL(for: definition)
    }

    static func environment(_ profile: ProviderLaunchProfile, home: URL,
                            inheriting source: [String: String]) throws -> [String: String] {
        if profile.providerID == AntigravityProfile.providerID {
            return AntigravityProfile.environment(inheriting: source, isolated: !profile.native)
        }
        let connection = ProviderConnection.global(profile.providerID)
        var result = source
        for key in connection.overrideKeys { result.removeValue(forKey: key) }
        // Even spelling the default directory explicitly selects a different Claude Keychain item.
        if profile.native && profile.providerID == "claude" { return result }
        let directory = try directory(profile, home: home)
        result[connection.selector] = directory.path
        return result
    }

    static func prepare(_ profile: ProviderLaunchProfile, home: URL) throws {
        let directory = try directory(profile, home: home)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try validateCredentialPaths(profile, home: home)
        guard !profile.native else { return }
        let common: [String]
        switch profile.providerID {
        case "claude": common = ["projects", "history.jsonl", "skills", "commands", "agents", "CLAUDE.md"]
        case "kimi": common = ["sessions", "skills", "AGENTS.md", "agents", "mcp.json", "tui.toml"]
        case "qwen": common = ["projects", "conversations", "skills", "commands", "QWEN.md"]
        default: common = []
        }
        let native = home.appendingPathComponent(nativeName(profile.providerID))
        for name in common {
            let source = native.appendingPathComponent(name), target = directory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            if let type = try? FileManager.default.attributesOfItem(atPath: target.path)[.type] as? FileAttributeType {
                if type == .typeSymbolicLink {
                    guard try FileManager.default.destinationOfSymbolicLink(atPath: target.path) == source.path else {
                        throw CodexTerminalLaunch.Failure.redirectedPath
                    }
                }
                // Existing independent state is never overwritten or migrated implicitly.
                continue
            }
            try FileManager.default.createSymbolicLink(atPath: target.path, withDestinationPath: source.path)
        }
    }

    static func validateCredentialPaths(_ profile: ProviderLaunchProfile, home: URL) throws {
        let root = try directory(profile, home: home)
        let names: [String]
        switch profile.providerID {
        case "claude": names = [".credentials.json", ".claude.json"]
        case "kimi": names = ["credentials", "credentials/kimi-code.json", "config.toml"]
        case "qwen": names = QwenAuthReader.credentialFiles
        case AntigravityProfile.providerID: return try AntigravityProfile.validate(directory: root)
        default: throw Failure.invalidProfile
        }
        for name in names { try CodexTerminalLaunch.checkPath(root.appendingPathComponent(name)) }
    }

    /// Records the account for new ordinary commands; terminals receive it through the shell
    /// launch environment while the native command path stays untouched.
    static func choose(_ profile: ProviderLaunchProfile, home: URL,
                       environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        guard nativeExecutable(profile.providerID, environment: environment) != nil else { throw Failure.missingCLI(profile.providerID) }
        try prepare(profile, home: home)
        try CodexTerminalLaunch.atomicWrite(JSONEncoder().encode(profile), to: selectionURL(profile.providerID, home: home), mode: 0o600)
        try ShellLaunchEnvironment.write(home: home)
    }

    struct Plan {
        let executable: URL
        let arguments: [String]
        let environment: [String: String]
        let profile: ProviderLaunchProfile?
        let directory: URL?
    }

    static func plan(_ providerID: String, arguments: [String], home: URL, environment: [String: String],
                     explicitProfile: ProviderLaunchProfile? = nil) throws -> Plan {
        guard let executable = nativeExecutable(providerID, environment: environment) else { throw Failure.missingCLI(providerID) }
        // Only an explicit one-off launch is routed. Ordinary commands run the native CLI as is.
        guard let profile = explicitProfile else {
            return Plan(executable: executable, arguments: arguments, environment: environment, profile: nil, directory: nil)
        }
        guard profile.providerID == providerID else { throw Failure.invalidProfile }
        let directory = try directory(profile, home: home)
        try validateCredentialPaths(profile, home: home)
        let scopeArguments = providerID == AntigravityProfile.providerID && !profile.native
            ? AntigravityProfile.arguments(directory: directory) : []
        return Plan(executable: executable, arguments: scopeArguments + arguments,
                    environment: try self.environment(profile, home: home, inheriting: environment), profile: profile, directory: directory)
    }

    static func validateClaudeLogin(_ plan: Plan, expected: ConnectionIdentity?) throws {
        let snapshot = ClaudeAuthReader(executableURL: plan.executable, environment: plan.environment).readSnapshot()
        guard snapshot.auth == .signedIn, let email = snapshot.account?.email, let profile = plan.profile else {
            throw Failure.invalidProfile
        }
        let identity = ConnectionIdentity(email: email, organizationID: snapshot.account?.organizationID)
        guard identity.email == ConnectionIdentity.normalize(profile.email),
              expected?.matches(identity) != false else { throw Failure.invalidProfile }
    }

    private static func validateSavedLogin(_ profile: ProviderLaunchProfile, directory: URL) throws {
        switch profile.providerID {
        case "kimi":
            let path = directory.appendingPathComponent(KimiCodeEnvironment(root: directory).credentialFile)
            try CodexTerminalLaunch.checkPath(path)
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            guard let data = try? Data(contentsOf: path), let login = try? decoder.decode(KimiCodeAuth.self, from: data),
                  [login.accessToken, login.refreshToken].contains(where: { $0?.isEmpty == false }) else {
                throw Failure.invalidProfile
            }
        case "qwen":
            guard QwenAuthReader.read(directory: directory) == .signedIn else { throw Failure.invalidProfile }
        case AntigravityProfile.providerID:
            let login = AntigravityLoginSnapshot.read(directory: profile.native ? nil : directory)
            guard login.auth == .signedIn || login.expired && login.credentialKey != nil,
                  let email = login.email, !email.isEmpty,
                  ConnectionIdentity.normalize(email) == ConnectionIdentity.normalize(profile.email) else {
                throw Failure.invalidProfile
            }
        default: break
        }
    }

    static func run(_ providerID: String, arguments: [String], explicitProfile: ProviderLaunchProfile? = nil,
                    expectedIdentity: ConnectionIdentity? = nil) -> Never {
        var marker: URL?
        do {
            let home = FileManager.default.homeDirectoryForCurrentUser, source = ProcessInfo.processInfo.environment
            let info = arguments == ["--fleet-launch-info"]
            let scoped = explicitProfile != nil
            let privateAntigravity = providerID == AntigravityProfile.providerID && explicitProfile?.native == false
            let antigravitySignOut = explicitProfile?.native == true && providerID == AntigravityProfile.providerID &&
                arguments == AntigravityProfile.nativeSignOutArguments
            let transition = !info && (providerID == "claude" && scoped || privateAntigravity)
                ? try ProviderTransitionLock(provider: providerID, home: home, exclusive: false) : nil
            defer { withExtendedLifetime(transition) {} }
            let plan = try plan(providerID, arguments: info ? [] : arguments, home: home, environment: source,
                                explicitProfile: explicitProfile)
            if info {
                print(String(data: try JSONSerialization.data(withJSONObject: ["providerID": providerID,
                    "accountID": plan.profile?.accountID ?? "native", "email": plan.profile?.email ?? "",
                    "credentialHome": plan.directory?.path ?? "native"], options: [.sortedKeys]), encoding: .utf8)!)
                exit(0)
            }
            if let profile = plan.profile, let directory = plan.directory {
                if privateAntigravity { try AntigravityProfile.requireIsolation(executable: plan.executable, environment: plan.environment) }
                if explicitProfile != nil { try validateSavedLogin(profile, directory: directory) }
                try prepare(profile, home: home)
                if providerID == "claude", !arguments.prefix(1).elementsEqual(["auth"]) {
                    try validateClaudeLogin(plan, expected: expectedIdentity)
                }
                if antigravitySignOut || arguments.first == "logout" || arguments.first == "login" ||
                    arguments.prefix(2).elementsEqual(["auth", "logout"]) || arguments.prefix(2).elementsEqual(["auth", "login"]) {
                    try CodexCredentialSwitch.checkLegacyConsumers(directory)
                } else { marker = try CodexTerminalLaunch.registerSession(directory: directory, owner: (providerID, profile.accountID, profile.accountID)) }
            }
            let logoutCommand: String?
            switch providerID {
            case "claude": logoutCommand = arguments.first == "auth" ? arguments.dropFirst().first : nil
            case "kimi": logoutCommand = arguments.first
            default: logoutCommand = nil
            }
            if antigravitySignOut {
                TerminalSignOutIntent.record(for: AccountLoginScope(provider: providerID), home: home)
            } else if TerminalSignOutIntent.isLogout(arguments, command: logoutCommand) {
                let selector = ProviderConnection.global(providerID).selector
                TerminalSignOutIntent.record(for: AccountLoginScope(provider: providerID, directory: plan.environment[selector]), home: home)
            }
            for key in source.keys where plan.environment[key] == nil { unsetenv(key) }
            for (key, value) in plan.environment { setenv(key, value, 1) }
            let values = ([plan.executable.path] + plan.arguments).map { strdup($0) }
            defer { for value in values { free(value) } }
            var argv = values + [nil]
            execv(plan.executable.path, &argv)
            throw Failure.missingCLI(providerID)
        } catch {
            if let marker { try? FileManager.default.removeItem(at: marker) }
            FileHandle.standardError.write(Data("AI Fleet: \(error.localizedDescription)\n".utf8)); exit(1)
        }
    }
}

@MainActor
final class ProviderLaunchStore: ObservableObject {
    struct SignInTarget: Equatable {
        let accountID: String
        let providerID: String
    }

    static let shared = ProviderLaunchStore()
    @Published private(set) var profiles: [ProviderLaunchProfile]
    @Published private(set) var selected: [String: String]
    @Published private(set) var message: String? {
        didSet { messageIsError = false }
    }
    /// Set after `message` for failures; confirmations stay out of the menu.
    @Published private(set) var messageIsError = false
    @Published private(set) var messageAccountID: String?
    @Published private(set) var messageProviderID: String?
    @Published private(set) var busy = false
    @Published private(set) var signingIn: SignInTarget?
    private var signInCancellation: LocalCommandCancellation?
    private var antigravityAuthentication: AntigravityAuthentication?
    private let defaults: UserDefaults
    private let home: URL

    /// The Keychain login plain `agy` reads. A store for any other home (tests, previews) keeps
    /// it in memory, so it can never read or replace the real login.
    struct NativeLoginStore {
        var read: () throws -> Data?
        var write: (Data) throws -> Void
    }
    var antigravityKeychain: NativeLoginStore

    init(defaults: UserDefaults = .standard, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.defaults = defaults; self.home = home
        if home.standardizedFileURL.path == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path {
            antigravityKeychain = NativeLoginStore(read: AntigravityNativeLogin.read, write: AntigravityNativeLogin.write)
        } else {
            final class Box { var login: Data? }
            let box = Box()
            antigravityKeychain = NativeLoginStore(read: { box.login }, write: { box.login = $0 })
        }
        let storedProfiles = defaults.data(forKey: ProviderTerminalLaunch.defaultsKey)
            .flatMap { try? JSONDecoder().decode([ProviderLaunchProfile].self, from: $0) } ?? []
        profiles = storedProfiles.filter { ProviderTerminalLaunch.providers.contains($0.providerID) }
        let storedSelections = defaults.dictionary(forKey: "terminal.providerSelections") as? [String: String] ?? [:]
        selected = storedSelections.filter { ProviderTerminalLaunch.providers.contains($0.key) }
    }

    func profile(_ providerID: String, accountID: String) -> ProviderLaunchProfile? {
        profiles.first { $0.providerID == providerID && $0.accountID == accountID }
    }

    func terminalProfile(for account: FleetAccount, providerID: String) throws -> ProviderLaunchProfile {
        guard ProviderTerminalLaunch.providers.contains(providerID),
              let connection = account.connection(for: providerID) else {
            throw ProviderTerminalLaunch.Failure.invalidProfile
        }
        let email = ConnectionIdentity.normalize(account.email)
        let canUseNative: Bool
        switch providerID {
        case "claude", AntigravityProfile.providerID: canUseNative = !email.isEmpty
        case ProviderCatalog.qwen.id: canUseNative = connection.configDirectory == nil
        default: canUseNative = connection.isNativeDefault
        }
        if var saved = profile(providerID, accountID: account.id) {
            let savedEmail = ConnectionIdentity.normalize(saved.email)
            guard (!saved.native || canUseNative), savedEmail.isEmpty || savedEmail == email else {
                throw ProviderTerminalLaunch.Failure.invalidProfile
            }
            saved.email = email
            return saved
        }
        guard canUseNative, connection.configDirectory == nil else { throw ProviderTerminalLaunch.Failure.invalidProfile }
        return ProviderLaunchProfile(providerID: providerID, accountID: account.id, email: email, native: true)
    }

    func launchInTerminal(accountID: String, connection: ProviderConnection, signOut: Bool = false) async {
        let providerID = connection.providerID
        do {
            guard let account = AccountStore.shared.accounts.first(where: { $0.id == accountID }),
                  account.connection(for: providerID)?.id == connection.id,
                  let executable = Bundle.main.executableURL else { throw ProviderTerminalLaunch.Failure.invalidProfile }
            if providerID == "codex" {
                _ = try CodexMonitoringStore.shared.terminalSelection(for: account)
            } else {
                _ = try terminalProfile(for: account, providerID: providerID)
            }
            let action = signOut ? [AccountTerminalLaunch.signOutOption] : []
            _ = try AccountTerminalLaunch.nativeArguments(for: providerID, action: action)
            try await AppSettings.shared.terminalApplication.open(executable,
                arguments: [AccountTerminalLaunch.option, providerID, accountID] + action,
                name: ProviderCatalog.definition(for: providerID)?.name ?? providerID)
            if signOut {
                messageAccountID = accountID
                messageProviderID = providerID
                message = "Antigravity's sign-out flow opened in Terminal."
            } else if messageAccountID == accountID && messageProviderID == providerID && messageIsError { message = nil }
        } catch {
            messageAccountID = accountID
            messageProviderID = providerID
            message = error.localizedDescription
            messageIsError = true
        }
    }

    /// Puts the chosen account's login into the Keychain item that plain `agy` reads. The login
    /// it replaces is first saved in its owner's Fleet profile, which is created when the owner
    /// only had the native login, so every account can be switched back to later.
    func switchAntigravityLogin(to account: FleetAccount,
                                accounts suppliedAccounts: [FleetAccount]? = nil) throws {
        let providerID = AntigravityProfile.providerID
        let accounts = suppliedAccounts ?? AccountStore.shared.accounts
        let target = ConnectionIdentity.normalize(account.email)
        let current = try antigravityKeychain.read()
        let currentEmail = current.flatMap(AntigravityNativeLogin.email)
        if let current, let currentEmail, currentEmail != target {
            guard let owner = accounts.first(where: {
                ConnectionIdentity.normalize($0.email) == currentEmail && $0.connection(for: providerID) != nil
            }) else {
                throw AntigravityNativeLogin.Failure(errorDescription:
                    "agy is signed in as \(currentEmail), which no AI Fleet account holds. Connect it in Settings → Accounts first so Switch can keep that login.")
            }
            if let saved = profile(providerID, accountID: owner.id), !saved.native {
                try AntigravityNativeLogin.save(current, to: ProviderTerminalLaunch.directory(saved, home: home))
            } else {
                let created = ProviderLaunchProfile(providerID: providerID, accountID: owner.id, email: currentEmail,
                                                    native: false, credentialHomeID: UUID().uuidString)
                let directory = try ProviderTerminalLaunch.directory(created, home: home)
                try ProviderTerminalLaunch.prepare(created, home: home)
                try AntigravityNativeLogin.save(current, to: directory)
                profiles.removeAll { $0.providerID == providerID && $0.accountID == owner.id }
                profiles.append(created)
                save()
            }
        }
        if currentEmail != target {
            guard let saved = profile(providerID, accountID: account.id), !saved.native else {
                throw AntigravityNativeLogin.Failure(errorDescription:
                    "\(account.email) has no saved Antigravity login. Use Sign in with Google for this account first.")
            }
            let json = try AntigravityNativeLogin.load(from: ProviderTerminalLaunch.directory(saved, home: home))
            guard AntigravityNativeLogin.email(json) == target else {
                throw AntigravityNativeLogin.Failure(errorDescription:
                    "The saved login for this account belongs to another Google account. Sign in with Google again.")
            }
            try antigravityKeychain.write(json)
        }
        selected[providerID] = account.id
        save()
    }

    func installShellIntegration() {
        do { try ShellLaunchEnvironment.install(home: home) }
        catch { message = "Terminal switching: \(error.localizedDescription)"; messageIsError = true }
    }

    func connection(_ profile: ProviderLaunchProfile, accounts: [FleetAccount]) -> ProviderConnection? {
        guard let original = accounts.first(where: { $0.id == profile.accountID })?.connection(for: profile.providerID),
              !profile.native, let directory = try? ProviderTerminalLaunch.directory(profile, home: home) else { return nil }
        return ProviderConnection(id: original.id, providerID: profile.providerID, configDirectory: directory.path, globalAssociation: true)
    }

    func switchAccount(_ account: FleetAccount, providerID: String, global: ProviderStatus,
                       observed: ProviderStatus? = nil,
                       accounts: [FleetAccount]? = nil,
                       environment: [String: String] = ProcessInfo.processInfo.environment,
                       confirmTerminalSetup: (() -> Bool)? = nil) {
        guard !busy, !SwitchCoordinator.shared.active.contains(providerID) else { return }
        messageAccountID = account.id; messageProviderID = providerID
        do {
            guard ProviderTerminalLaunch.nativeExecutable(providerID, environment: environment) != nil else {
                throw ProviderTerminalLaunch.Failure.missingCLI(providerID)
            }
            if providerID == AntigravityProfile.providerID {
                guard let identity = ConnectionIdentity(status: observed ?? global),
                      identity.email == ConnectionIdentity.normalize(account.email) else {
                    throw ProviderTerminalLaunch.Failure.invalidProfile
                }
                try switchAntigravityLogin(to: account, accounts: accounts)
                message = "agy now uses \(account.email). Sessions already running keep the login they started with."
                messageIsError = false
                StatusService.shared.refresh()
                return
            }
            if !ShellLaunchEnvironment.isHookLoaded(home: home), let confirmTerminalSetup, !confirmTerminalSetup() { return }
            let existing = profile(providerID, accountID: account.id)
            let matches = global.authentication == .signedIn && !account.email.isEmpty &&
                global.account?.email?.caseInsensitiveCompare(account.email) == .orderedSame
            let profile = existing ?? ProviderLaunchProfile(providerID: providerID, accountID: account.id,
                                                           email: account.email, native: matches)
            if providerID == "claude" {
                SwitchCoordinator.shared.perform(provider: providerID, current: selected[providerID], validate: {
                    guard let executable = ProviderTerminalLaunch.nativeExecutable(providerID, environment: environment) else {
                        throw SwitchRecoveryError.identity
                    }
                    let scoped = try ProviderTerminalLaunch.environment(profile, home: self.home, inheriting: environment)
                    let snapshot = await Task.detached(priority: .utility) {
                        ClaudeAuthReader(executableURL: executable, environment: scoped).readSnapshot()
                    }.value
                    guard snapshot.auth == .signedIn,
                          snapshot.account?.email?.caseInsensitiveCompare(account.email) == .orderedSame else {
                        throw SwitchRecoveryError.identity
                    }
                }, commit: { [self] in
                    try ProviderTerminalLaunch.choose(profile, home: home, environment: environment)
                    if existing == nil { profiles.append(profile) }
                    selected[providerID] = account.id
                    save()
                    message = "Account selected for the next Claude command."
                }, resolved: { [weak self] in
                    guard let self, self.message == SwitchRecoveryError.unknownProcesses.localizedDescription ||
                        self.message == SwitchRecoveryError.timedOut.localizedDescription else { return }
                    self.message = nil
                }, failure: { [weak self] error in self?.message = error.localizedDescription; self?.messageIsError = true })
            } else {
            try ProviderTerminalLaunch.choose(profile, home: home, environment: environment)
            if existing == nil { profiles.append(profile) }
            selected[providerID] = account.id
            save()
            message = "Default for the next \(providerID) launch. Running agents keep their accounts."
            }
        } catch { message = error.localizedDescription; messageIsError = true }
    }

    func cancelSignIn() {
        guard let signingIn else { return }
        signInCancellation?.cancel()
        antigravityAuthentication?.cancel()
        messageAccountID = signingIn.accountID
        messageProviderID = signingIn.providerID
        message = "Cancelling sign-in…"
    }

    func signIn(_ account: FleetAccount, providerID: String, executable: URL? = nil,
                statusService suppliedStatus: StatusService? = nil) {
        guard !busy, !SwitchCoordinator.shared.active.contains(providerID) else { return }
        if providerID == GLMCodingPlan.providerID {
            SettingsNavigation.shared.editCodingPlan(for: account.id)
            return
        }
        // Providers without per-account launch profiles share the native CLI login.
        guard ProviderTerminalLaunch.providers.contains(providerID) || providerID == "codex" else {
            AccountStore.shared.signInGlobally(providerID, accountID: account.id); return
        }
        messageAccountID = account.id; messageProviderID = providerID
        if providerID == AntigravityProfile.providerID {
            signInAntigravity(account, executable: executable, statusService: suppliedStatus ?? StatusService.shared)
            return
        }
        // Qwen has one native login and no Switch: sign-in happens inside Qwen Code.
        if providerID == "qwen" {
            messageIsError = false
            message = (suppliedStatus ?? StatusService.shared).qwen.authentication == .signedIn
                ? nil : "Start qwen in your terminal and use /auth to connect your Qwen account or API provider."
            return
        }
        do {
            var profile = ProviderLaunchProfile(providerID: providerID, accountID: account.id, email: account.email, native: false)
            if providerID == "claude" {
                let key = "accounts.pendingClaude.\(account.id)"
                profile.credentialHomeID = defaults.string(forKey: key) ?? UUID().uuidString
                defaults.set(profile.credentialHomeID, forKey: key)
            }
            let directory = try ProviderTerminalLaunch.directory(profile, home: home)
            try CodexCredentialSwitch.checkLegacyConsumers(directory)
            try ProviderTerminalLaunch.validateCredentialPaths(profile, home: home)
            try ProviderTerminalLaunch.prepare(profile, home: home)
            guard ["claude", "kimi"].contains(providerID) else {
                message = "Complete native sign-in on the first \(providerID) launch after Switch. Existing sessions and their logins are unchanged."
                return
            }
            guard let executable = executable ?? ProviderCatalog.executableURL(for: ProviderCatalog.definition(for: providerID)!) else {
                throw ProviderTerminalLaunch.Failure.missingCLI(providerID)
            }
            let environment = try ProviderTerminalLaunch.environment(profile, home: home, inheriting: ProcessInfo.processInfo.environment)
            let arguments = ProviderCatalog.loginArguments(for: providerID, email: account.email)
            let cancellation = LocalCommandCancellation()
            signInCancellation = cancellation
            signingIn = SignInTarget(accountID: account.id, providerID: providerID)
            busy = true
            message = "Complete \(providerID) sign-in in your browser. The default launch account is unchanged."
            Task {
                let statusService = suppliedStatus ?? StatusService.shared
                defer {
                    if cancellation.isCancelled { message = "Sign-in cancelled." }
                    signInCancellation = nil
                    signingIn = nil
                    busy = false
                    statusService.refresh()
                }
                await statusService.joinRefreshBeforeAccountAuth()
                guard !cancellation.isCancelled else { return }
                if providerID == "claude" { StatusService.invalidateClaudeQuota(directory: directory.path) }
                let result = await Task.detached(priority: .utility) {
                    LocalCommandReader.read(executableURL: executable, arguments: arguments,
                                            timeout: 600, environment: environment, cancellation: cancellation)
                }.value
                guard !cancellation.isCancelled else { return }
                let verified: Bool
                var failureMessage = "Sign-in failed. Retry browser sign-in."
                if providerID == "claude", result?.exitCode == 0 {
                    let snapshot = await Task.detached(priority: .utility) {
                        ClaudeAuthReader(executableURL: executable, environment: environment).readSnapshot(cancellation: cancellation)
                    }.value
                    guard !cancellation.isCancelled else { return }
                    if snapshot.auth == .signedIn, let email = snapshot.account?.email {
                        let identity = ConnectionIdentity(email: email, organizationID: snapshot.account?.organizationID)
                        verified = AccountStore.shared.confirmIdentity(identity, provider: providerID, accountID: account.id)
                        let expectedEmail = ConnectionIdentity.normalize(account.email)
                        if verified {
                            profile.email = identity.email
                        } else if !expectedEmail.isEmpty && identity.email != expectedEmail {
                            failureMessage = "The browser signed in to a different Claude account. Select the email shown for this account."
                        } else {
                            failureMessage = "Claude sign-in could not be verified for this account or workspace."
                        }
                    } else { verified = false }
                } else { verified = result?.exitCode == 0 }
                if verified {
                    defaults.removeObject(forKey: "accounts.pendingClaude.\(account.id)")
                    profiles.removeAll { $0.providerID == providerID && $0.accountID == account.id }
                    profiles.append(profile); save()
                }
                message = verified ? "Sign-in finished. Use Switch to choose this account for new launches." : failureMessage
                messageIsError = !verified
            }
        } catch { message = error.localizedDescription; messageIsError = true }
    }

    private func signInAntigravity(_ account: FleetAccount, executable: URL?, statusService: StatusService) {
        let providerID = AntigravityProfile.providerID
        guard let executable = executable ?? ProviderCatalog.executableURL(for: ProviderCatalog.antigravity) else {
            message = ProviderTerminalLaunch.Failure.missingCLI("Antigravity").localizedDescription
            messageIsError = true
            return
        }
        var profile = ProviderLaunchProfile(providerID: providerID, accountID: account.id, email: account.email,
                                            native: false, credentialHomeID: UUID().uuidString)
        do {
            let directory = try ProviderTerminalLaunch.directory(profile, home: home)
            try ProviderTerminalLaunch.prepare(profile, home: home)
            let operation = AntigravityAuthentication()
            antigravityAuthentication = operation
            signingIn = SignInTarget(accountID: account.id, providerID: providerID)
            busy = true
            message = "Complete Antigravity sign-in in your browser."
            Task {
                var accepted = false
                defer {
                    if !accepted { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
                    if operation.isCancelled { message = "Sign-in cancelled." }
                    antigravityAuthentication = nil
                    signingIn = nil
                    busy = false
                    statusService.refresh()
                }
                await statusService.joinRefreshBeforeAccountAuth()
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try operation.run(executable: executable, directory: directory)
                    }.value
                    guard !operation.isCancelled else { return }
                    let status = await AntigravityQuota.check(directory: directory, manualRequestID: UUID(), executable: executable)
                    guard !operation.isCancelled else { return }
                    guard let identity = ConnectionIdentity(status: status) else {
                        message = "Antigravity sign-in could not be verified. Retry Google sign-in."
                        messageIsError = true
                        return
                    }
                    let accounts = AccountStore.shared
                    guard accounts.confirmIdentity(identity, provider: providerID, accountID: account.id) else {
                        message = "Google signed in with a different account. Choose the email shown for this account."
                        messageIsError = true
                        return
                    }
                    profile.email = identity.email
                    profiles.removeAll { $0.providerID == providerID && $0.accountID == account.id }
                    profiles.append(profile)
                    save()
                    accepted = true
                    if let original = accounts.accounts.first(where: { $0.id == account.id })?.connection(for: providerID),
                       let source = connection(profile, accounts: accounts.accounts) {
                        statusService.applyScopedStatus(status, connection: source, expectedEmail: identity.email, presentation: original)
                    }
                    message = "Sign-in finished. Use Switch to make agy use this account."
                } catch {
                    message = error.localizedDescription
                    messageIsError = !operation.isCancelled
                }
            }
        } catch { message = error.localizedDescription; messageIsError = true }
    }

    func signOut(_ account: FleetAccount, providerID: String) {
        guard !busy, !SwitchCoordinator.shared.active.contains(providerID) else { return }
        messageAccountID = account.id; messageProviderID = providerID
        if providerID == GLMCodingPlan.providerID, let connection = account.connection(for: providerID) {
            do {
                try GLMCodingPlan.removeKey(for: connection)
                message = nil
                messageIsError = false
                StatusService.shared.codingPlanKeyChanged(for: connection)
            } catch {
                message = error.localizedDescription
                messageIsError = true
            }
            return
        }
        if providerID == AntigravityProfile.providerID, profile(providerID, accountID: account.id)?.native != false,
           let connection = account.connection(for: providerID) {
            Task { await launchInTerminal(accountID: account.id, connection: connection, signOut: true) }
            return
        }
        guard let profile = profile(providerID, accountID: account.id), !profile.native else {
            Task { await StatusService.shared.signOutGlobally(providerID) }
            return
        }
        let home = self.home
        do {
            let directory = try ProviderTerminalLaunch.directory(profile, home: home)
            try CodexCredentialSwitch.checkLegacyConsumers(directory)
            try ProviderTerminalLaunch.validateCredentialPaths(profile, home: home)
            let environment = try ProviderTerminalLaunch.environment(profile, home: home, inheriting: ProcessInfo.processInfo.environment)
            busy = true
            Task {
                await StatusService.shared.joinRefreshBeforeAccountAuth()
                StatusService.shared.suppressAccountSignOut(AccountLoginScope(provider: providerID, directory: directory.path))
                if providerID == "claude" { StatusService.invalidateClaudeQuota(directory: directory.path) }
                let result = await Task.detached(priority: .utility) { () -> String? in
                    do {
                        if providerID == AntigravityProfile.providerID {
                            try AntigravityProfile.clearLogin(directory: directory, home: home)
                        } else if ["claude", "kimi"].contains(providerID) {
                            guard let executable = ProviderTerminalLaunch.nativeExecutable(providerID, environment: environment),
                                  let result = LocalCommandReader.read(executableURL: executable,
                                    arguments: providerID == "claude" ? ["auth", "logout"] : ["logout"], timeout: 30,
                                    environment: environment), result.exitCode == 0 else {
                                return "Native sign-out did not complete. Credentials were not removed by AI Fleet."
                            }
                        } else {
                            if providerID == "qwen", QwenAuthReader.usesAPIKey(directory: directory) {
                                return ProviderLogout.qwenAPIKeyMessage
                            }
                            let names = QwenAuthReader.credentialFiles
                            for name in names { try CodexTerminalLaunch.checkPath(directory.appendingPathComponent(name)) }
                            for name in names {
                                let file = directory.appendingPathComponent(name)
                                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                            }
                        }
                        return nil
                    } catch { return error.localizedDescription }
                }.value
                busy = false; message = result ?? "This account's local login was cleared. Other account homes were retained."
                messageIsError = result != nil
                StatusService.shared.refresh()
            }
        } catch { message = error.localizedDescription; messageIsError = true }
    }

    func forget(_ accountID: String) throws {
        guard !busy, SwitchCoordinator.shared.active.isEmpty else { throw CodexAuthenticationError.busy }
        for (providerID, selectedID) in selected where selectedID == accountID {
            try removeSelection(providerID)
        }
        profiles.removeAll { $0.accountID == accountID }; save()
        try ShellLaunchEnvironment.write(home: home)
    }

    func forgetProvider(_ provider: String, accountID: String) throws {
        guard !busy, !SwitchCoordinator.shared.active.contains(provider) else { throw CodexAuthenticationError.busy }
        if selected[provider] == accountID { try removeSelection(provider) }
        profiles.removeAll { $0.providerID == provider && $0.accountID == accountID }
        save()
        if provider != AntigravityProfile.providerID { try ShellLaunchEnvironment.write(home: home) }
    }

    private func removeSelection(_ provider: String) throws {
        if provider != AntigravityProfile.providerID {
            let file = try ProviderTerminalLaunch.selectionURL(provider, home: home)
            try CodexTerminalLaunch.checkPath(file)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
        selected.removeValue(forKey: provider)
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(profiles), forKey: ProviderTerminalLaunch.defaultsKey)
        defaults.set(selected, forKey: "terminal.providerSelections")
    }
}
