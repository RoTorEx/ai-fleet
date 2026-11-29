import Darwin
import Foundation

enum TerminalCommandIntegration {
    static let zshLoginPath = #"export PATH="$HOME/.local/share/ai-fleet/bin:$PATH""#

    static func managedDirectory(home: URL) -> URL {
        home.appendingPathComponent(".local/share/ai-fleet/bin", isDirectory: true)
    }

    static func directory(_ home: URL, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let managed = managedDirectory(home: home)
        let first = environment["PATH"]?.split(separator: ":", omittingEmptySubsequences: false).first
        if first.map(String.init) == managed.path { return managed }

        // GUI launches do not inherit the user's interactive shell PATH.
        let login = home.appendingPathComponent(".zlogin")
        if let startup = try? String(contentsOf: login, encoding: .utf8),
           startup.split(whereSeparator: \.isNewline).contains(Substring(zshLoginPath)) {
            return managed
        }
        return home.appendingPathComponent(".local/bin", isDirectory: true)
    }

    /// A native command can own the legacy path. Offer setup before any switch policy runs.
    @MainActor
    static func prepareSwitch(_ provider: String, home: URL, application: URL, environment: [String: String],
                              confirmSetup: (() -> Bool)?) throws -> Bool {
        do {
            if provider == "codex" {
                _ = try CodexTerminalLaunch.validatedShimPath(home: home, environment: environment)
            } else {
                _ = try ProviderTerminalLaunch.validatedShimPaths(provider, home: home, environment: environment)
            }
            return true
        } catch {
            guard confirmSetup != nil, directory(home, environment: environment) != managedDirectory(home: home) else {
                throw error
            }
        }

        let login = home.appendingPathComponent(".zlogin")
        let shell = environment["SHELL"] ?? getpwuid(getuid()).map { String(cString: $0.pointee.pw_shell) }
        let dotDirectory = environment["ZDOTDIR"] ?? home.path
        var info = stat()
        guard shell.map({ URL(fileURLWithPath: $0).lastPathComponent }) == "zsh",
              URL(fileURLWithPath: dotDirectory).standardizedFileURL.path == home.standardizedFileURL.path,
              lstat(login.path, &info) != 0, errno == ENOENT else {
            throw ProviderTerminalLaunch.Failure.shellSetupRequired
        }

        let managed = ["PATH": managedDirectory(home: home).path]
        _ = try CodexTerminalLaunch.validatedShimPath(home: home, environment: managed)
        for name in ProviderTerminalLaunch.providers {
            _ = try ProviderTerminalLaunch.validatedShimPaths(name, home: home, environment: managed)
        }
        guard confirmSetup?() == true else { return false }
        guard lstat(login.path, &info) != 0, errno == ENOENT else {
            throw ProviderTerminalLaunch.Failure.shellSetupRequired
        }

        try CodexTerminalLaunch.installShim(home: home, application: application, environment: managed)
        for name in ProviderTerminalLaunch.providers {
            try ProviderTerminalLaunch.installShim(name, home: home, application: application, environment: managed)
        }
        try CodexTerminalLaunch.atomicWrite(Data((zshLoginPath + "\n").utf8), to: login, mode: 0o600, replacingExisting: false)
        return true
    }
}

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
        case missingCLI(String), invalidProfile, commandConflict(String), shellSetupRequired
        var errorDescription: String? {
            switch self {
            case .missingCLI(let name): return "The native \(name) CLI is not installed or could not be found."
            case .invalidProfile: return "The selected provider account profile is invalid. Reconnect it in Settings → Accounts."
            case .commandConflict(let name): return "The \(name) command path is owned outside AI Fleet."
            case .shellSetupRequired:
                return "For Switch, put ~/.local/share/ai-fleet/bin first in your shell PATH, then reopen AI Fleet and the terminal."
            }
        }
    }
    static let marker = "# AI Fleet provider command integration v1"
    static let providers = ["claude", "kimi", "qwen", "gemini"]
    static let defaultsKey = "terminal.providerProfiles"

    static func directory(_ profile: ProviderLaunchProfile, home: URL) throws -> URL {
        // The migrated native account retains its reserved ID when it gains an email.
        guard providers.contains(profile.providerID),
              profile.accountID == FleetAccount.defaultID || UUID(uuidString: profile.accountID) != nil else {
            throw Failure.invalidProfile
        }
        guard profile.credentialHomeID == nil || UUID(uuidString: profile.credentialHomeID!) != nil else { throw Failure.invalidProfile }
        let base: URL
        if profile.native {
            base = home
        } else {
            base = CodexTerminalLaunch.support(home: home).appendingPathComponent("ProviderProfiles/\(profile.providerID)/\(profile.credentialHomeID ?? profile.accountID)")
        }
        let result = profile.native ? base.appendingPathComponent(nativeName(profile.providerID)) :
            profile.providerID == "gemini" ? base.appendingPathComponent(".gemini") : base
        try CodexTerminalLaunch.checkPath(result)
        return result
    }

    static func nativeName(_ providerID: String) -> String {
        ["claude": ".claude", "kimi": ".kimi-code", "qwen": ".qwen", "gemini": ".gemini"][providerID] ?? ""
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
        let connection = ProviderConnection.global(profile.providerID)
        var result = source
        for key in connection.overrideKeys { result.removeValue(forKey: key) }
        // Even spelling the default directory explicitly selects a different Claude Keychain item.
        if profile.native && profile.providerID == "claude" { return result }
        let directory = try directory(profile, home: home)
        // Gemini's selector is a parent home, unlike the direct config homes of other CLIs.
        result[connection.selector] = profile.providerID == "gemini" ? directory.deletingLastPathComponent().path : directory.path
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
        case "gemini": common = ["tmp", "history", "skills", "commands", "GEMINI.md"]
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
        case "gemini": names = ["oauth_creds.json", "google_accounts.json"]
        default: throw Failure.invalidProfile
        }
        for name in names { try CodexTerminalLaunch.checkPath(root.appendingPathComponent(name)) }
    }

    static func choose(_ profile: ProviderLaunchProfile, home: URL, application: URL,
                       environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        guard nativeExecutable(profile.providerID, environment: environment) != nil else { throw Failure.missingCLI(profile.providerID) }
        try installShim(profile.providerID, home: home, application: application, environment: environment)
        try prepare(profile, home: home)
        try CodexTerminalLaunch.atomicWrite(JSONEncoder().encode(profile), to: selectionURL(profile.providerID, home: home), mode: 0o600)
    }

    static func validatedShimPaths(_ providerID: String, home: URL,
                                   environment: [String: String] = ProcessInfo.processInfo.environment) throws -> [URL] {
        guard providers.contains(providerID) else { throw Failure.invalidProfile }
        let bin = TerminalCommandIntegration.directory(home, environment: environment)
        try CodexTerminalLaunch.checkPath(bin)
        let names = ProviderCatalog.definition(for: providerID)?.executableNames ?? [providerID]
        let paths = names.map { bin.appendingPathComponent($0) }
        for shim in paths {
            var item = stat()
            if lstat(shim.path, &item) == 0 {
                // The native installer can own a symlink at this exact command path.
                guard item.st_mode & S_IFMT == S_IFREG, isShim(shim) else { throw Failure.commandConflict(providerID) }
            } else if errno != ENOENT {
                throw CodexTerminalLaunch.Failure.preparationFailed
            }
        }
        return paths
    }

    static func installShim(_ providerID: String, home: URL, application: URL,
                            environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        let paths = try validatedShimPaths(providerID, home: home, environment: environment)
        let executable = application.appendingPathComponent("Contents/MacOS/AIFleet")
        let script = "#!/bin/sh\n\(marker)\nexec \(ClaudeProfileLaunch.shellQuote(executable.path)) --fleet-provider \(providerID) \"$@\"\n"
        for shim in paths { try CodexTerminalLaunch.atomicWrite(Data(script.utf8), to: shim, mode: 0o700) }
    }

    struct Plan {
        let executable: URL
        let arguments: [String]
        let environment: [String: String]
        let profile: ProviderLaunchProfile?
        let directory: URL?
    }

    static func shouldRoute(_ providerID: String, arguments: [String], environment: [String: String]) -> Bool {
        let connection = ProviderConnection.global(providerID)
        let explicit = connection.overrideKeys.contains { environment[$0] != nil }
        let nativeCommand = arguments.contains("--help") || arguments.contains("--version") || arguments.contains("-h") || arguments.contains("-V") || arguments.contains("-v") ||
            ["update", "upgrade", "completion", "serve", "daemon", "remote-control"].contains(arguments.first ?? "")
        return !explicit && !nativeCommand
    }

    static func plan(_ providerID: String, arguments: [String], home: URL, environment: [String: String],
                     explicitProfile: ProviderLaunchProfile? = nil) throws -> Plan {
        guard let executable = nativeExecutable(providerID, environment: environment) else { throw Failure.missingCLI(providerID) }
        let profile = try explicitProfile ?? (shouldRoute(providerID, arguments: arguments, environment: environment)
            ? read(providerID, home: home) : nil)
        guard let profile else {
            return Plan(executable: executable, arguments: arguments, environment: environment, profile: nil, directory: nil)
        }
        guard profile.providerID == providerID else { throw Failure.invalidProfile }
        let directory = try directory(profile, home: home)
        try validateCredentialPaths(profile, home: home)
        return Plan(executable: executable, arguments: arguments,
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
            let files = QwenAuthReader.credentialFiles.map { directory.appendingPathComponent($0) }
            guard QwenAuthReader.read(urls: files) == .signedIn else { throw Failure.invalidProfile }
        case "gemini":
            let login = GeminiLoginSnapshot.read(home: directory.deletingLastPathComponent())
            guard login.supported, login.auth == .signedIn || login.canRefresh,
                  profile.email.isEmpty || login.email.map(ConnectionIdentity.normalize) == ConnectionIdentity.normalize(profile.email) else {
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
            let scoped = explicitProfile != nil || shouldRoute(providerID, arguments: arguments, environment: source)
            let transition = !info && providerID == "claude" && scoped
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
                if explicitProfile != nil { try validateSavedLogin(profile, directory: directory) }
                try prepare(profile, home: home)
                if providerID == "claude", !arguments.prefix(1).elementsEqual(["auth"]) {
                    try validateClaudeLogin(plan, expected: expectedIdentity)
                }
                if arguments.first == "logout" || arguments.first == "login" || arguments.prefix(2).elementsEqual(["auth", "logout"]) || arguments.prefix(2).elementsEqual(["auth", "login"]) {
                    try CodexCredentialSwitch.checkLegacyConsumers(directory)
                } else { marker = try CodexTerminalLaunch.registerSession(directory: directory, owner: (providerID, profile.accountID, profile.accountID)) }
            }
            let logoutCommand: String?
            switch providerID {
            case "claude": logoutCommand = arguments.first == "auth" ? arguments.dropFirst().first : nil
            case "kimi": logoutCommand = arguments.first
            default: logoutCommand = nil
            }
            if TerminalSignOutIntent.isLogout(arguments, command: logoutCommand) {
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
    private let defaults: UserDefaults
    private let home: URL

    init(defaults: UserDefaults = .standard, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.defaults = defaults; self.home = home
        profiles = defaults.data(forKey: ProviderTerminalLaunch.defaultsKey)
            .flatMap { try? JSONDecoder().decode([ProviderLaunchProfile].self, from: $0) } ?? []
        selected = defaults.dictionary(forKey: "terminal.providerSelections") as? [String: String] ?? [:]
    }

    func profile(_ providerID: String, accountID: String) -> ProviderLaunchProfile? {
        profiles.first { $0.providerID == providerID && $0.accountID == accountID }
    }

    func terminalProfile(for account: FleetAccount, providerID: String) throws -> ProviderLaunchProfile {
        guard ProviderTerminalLaunch.providers.contains(providerID), let connection = account.connection(for: providerID) else {
            throw ProviderTerminalLaunch.Failure.invalidProfile
        }
        let email = ConnectionIdentity.normalize(account.email)
        let canUseNative = ["claude", "gemini"].contains(providerID) ? !email.isEmpty : connection.isNativeDefault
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

    func launchInTerminal(accountID: String, connection: ProviderConnection) async {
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
            try await AppSettings.shared.terminalApplication.open(executable,
                arguments: [AccountTerminalLaunch.option, providerID, accountID],
                name: ProviderCatalog.definition(for: providerID)?.name ?? providerID)
            if messageAccountID == accountID && messageProviderID == providerID && messageIsError { message = nil }
        } catch {
            messageAccountID = accountID
            messageProviderID = providerID
            message = error.localizedDescription
            messageIsError = true
        }
    }

    func installCommandIntegration() {
        do {
            if TerminalCommandIntegration.directory(home) == TerminalCommandIntegration.managedDirectory(home: home) {
                try CodexTerminalLaunch.installShim(home: home, application: Bundle.main.bundleURL)
            } else {
                try CodexTerminalLaunch.refreshShimIfInstalled(home: home, application: Bundle.main.bundleURL)
            }
        }
        catch { messageProviderID = "codex"; message = "codex: \(error.localizedDescription)"; messageIsError = true }
        for provider in ProviderTerminalLaunch.providers {
            do { try ProviderTerminalLaunch.installShim(provider, home: home, application: Bundle.main.bundleURL) }
            catch ProviderTerminalLaunch.Failure.commandConflict { continue }
            catch { messageProviderID = provider; message = "\(provider): \(error.localizedDescription)"; messageIsError = true }
        }
    }

    func connection(_ profile: ProviderLaunchProfile, accounts: [FleetAccount]) -> ProviderConnection? {
        guard let original = accounts.first(where: { $0.id == profile.accountID })?.connection(for: profile.providerID),
              !profile.native, let directory = try? ProviderTerminalLaunch.directory(profile, home: home) else { return nil }
        return ProviderConnection(id: original.id, providerID: profile.providerID, configDirectory: directory.path, globalAssociation: true)
    }

    func switchAccount(_ account: FleetAccount, providerID: String, global: ProviderStatus,
                       environment: [String: String] = ProcessInfo.processInfo.environment,
                       confirmTerminalSetup: (() -> Bool)? = nil) {
        guard !busy, !SwitchCoordinator.shared.active.contains(providerID) else { return }
        messageAccountID = account.id; messageProviderID = providerID
        do {
            guard ProviderTerminalLaunch.nativeExecutable(providerID, environment: environment) != nil else {
                throw ProviderTerminalLaunch.Failure.missingCLI(providerID)
            }
            guard try TerminalCommandIntegration.prepareSwitch(providerID, home: home, application: Bundle.main.bundleURL,
                                                               environment: environment, confirmSetup: confirmTerminalSetup) else { return }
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
                    try ProviderTerminalLaunch.choose(profile, home: home, application: Bundle.main.bundleURL, environment: environment)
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
            try ProviderTerminalLaunch.choose(profile, home: home, application: Bundle.main.bundleURL, environment: environment)
            if existing == nil { profiles.append(profile) }
            selected[providerID] = account.id
            save()
            message = "Default for the next \(providerID) launch. Running agents keep their accounts."
            }
        } catch { message = error.localizedDescription; messageIsError = true }
    }

    func cancelSignIn() {
        guard let signInCancellation, let signingIn else { return }
        signInCancellation.cancel()
        messageAccountID = signingIn.accountID
        messageProviderID = signingIn.providerID
        message = "Cancelling sign-in…"
    }

    func signIn(_ account: FleetAccount, providerID: String, executable: URL? = nil) {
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
                message = providerID == "qwen"
                    ? "Select Switch, start qwen in your terminal and use /auth to connect your Qwen account or API provider."
                    : "Complete native sign-in on the first \(providerID) launch after Switch. Existing sessions and their logins are unchanged."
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
                defer {
                    if cancellation.isCancelled { message = "Sign-in cancelled." }
                    signInCancellation = nil
                    signingIn = nil
                    busy = false
                    StatusService.shared.refresh()
                }
                await StatusService.shared.joinRefreshBeforeAccountAuth()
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
        guard let profile = profile(providerID, accountID: account.id), !profile.native else {
            Task { await StatusService.shared.signOutGlobally(providerID) }
            return
        }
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
                        if ["claude", "kimi"].contains(providerID) {
                            guard let executable = ProviderTerminalLaunch.nativeExecutable(providerID, environment: environment),
                                  let result = LocalCommandReader.read(executableURL: executable,
                                    arguments: providerID == "claude" ? ["auth", "logout"] : ["logout"], timeout: 30,
                                    environment: environment), result.exitCode == 0 else {
                                return "Native sign-out did not complete. Credentials were not removed by AI Fleet."
                            }
                        } else {
                            let names = providerID == "gemini" ? ["oauth_creds.json"] : QwenAuthReader.credentialFiles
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
                StatusService.shared.refresh()
            }
        } catch { message = error.localizedDescription; messageIsError = true }
    }

    func forget(_ accountID: String) throws {
        guard !busy, SwitchCoordinator.shared.active.isEmpty else { throw CodexAuthenticationError.busy }
        for (providerID, selectedID) in selected where selectedID == accountID {
            let file = try ProviderTerminalLaunch.selectionURL(providerID, home: home)
            try CodexTerminalLaunch.checkPath(file)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            selected.removeValue(forKey: providerID)
        }
        profiles.removeAll { $0.accountID == accountID }; save()
    }

    func forgetProvider(_ provider: String, accountID: String) throws {
        guard !busy, !SwitchCoordinator.shared.active.contains(provider) else { throw CodexAuthenticationError.busy }
        if selected[provider] == accountID {
            let file = try ProviderTerminalLaunch.selectionURL(provider, home: home)
            try CodexTerminalLaunch.checkPath(file)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            selected.removeValue(forKey: provider)
        }
        profiles.removeAll { $0.providerID == provider && $0.accountID == accountID }
        save()
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(profiles), forKey: ProviderTerminalLaunch.defaultsKey)
        defaults.set(selected, forKey: "terminal.providerSelections")
    }
}
