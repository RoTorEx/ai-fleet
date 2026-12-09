import Foundation

extension Notification.Name {
    static let fleetSelectionChanged = Notification.Name("dev.ai-fleet.selectionChanged")
}

/// Non-interactive CLI entry point invoked by the `ai-fleet` zsh function (`AIFleet --fleet-cli ...`).
@MainActor
enum FleetCLI {
    static let option = "--fleet-cli"

    private static let badgeAliases: [(index: Int, names: [String])] = [
        (0, ["α", "a", "alpha", "1"]),
        (1, ["β", "b", "beta", "2"]),
        (2, ["γ", "c", "gamma", "3"]),
        (3, ["δ", "d", "delta", "4"]),
        (4, ["ε", "e", "epsilon", "5"]),
        (5, ["ζ", "z", "zeta", "6"]),
        (6, ["η", "h", "eta", "7"]),
        (7, ["θ", "theta", "8"]),
        (8, ["ι", "i", "iota", "9"]),
        (9, ["κ", "k", "kappa", "10"]),
    ]

    static func resolveProvider(_ raw: String) -> String? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "codex": return "codex"
        case "claude": return "claude"
        case "antigravity", "agy": return AntigravityProfile.providerID
        case "kimi": return "kimi"
        default: return nil
        }
    }

    static func resolveAccount(_ query: String, in candidates: [FleetAccount]) -> FleetAccount? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        // 1. Exact ID or exact Greek badge.
        if let match = candidates.first(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame || $0.badge == trimmed }) {
            return match
        }
        // 2. ASCII alias / Greek name / 1-based position (a/alpha/1 -> α, b/beta/2 -> β, ...).
        if let entry = badgeAliases.first(where: { $0.names.contains(lower) }),
           let match = candidates.first(where: { $0.badgeIndex == entry.index }) {
            return match
        }
        // 3. Exact email or name (case-insensitive).
        let exactEmail = candidates.filter { !$0.email.isEmpty && $0.email.caseInsensitiveCompare(trimmed) == .orderedSame }
        if exactEmail.count == 1 { return exactEmail[0] }
        let exactName = candidates.filter { !$0.name.isEmpty && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
        if exactName.count == 1 { return exactName[0] }
        // 4. Unique email prefix match (e.g. "work@" or "alex").
        let prefixMatches = candidates.filter { $0.email.lowercased().hasPrefix(lower) }
        if prefixMatches.count == 1 { return prefixMatches[0] }
        return nil
    }

    static func run(_ arguments: [String]) -> Never {
        let command = arguments.first?.lowercased() ?? "status"
        switch command {
        case "help", "-h", "--help":
            printUsage()
            exit(0)
        case "status", "list", "ls":
            printStatus()
            exit(0)
        case "use", "switch":
            let rest = Array(arguments.dropFirst())
            guard rest.count == 2 else {
                writeError("Usage: ai-fleet use <codex|claude|agy|kimi> <badge|email|name>\n")
                exit(2)
            }
            exit(performSwitch(providerInput: rest[0], targetInput: rest[1]))
        default:
            // Shorthand: `ai-fleet codex b` works like `ai-fleet use codex b`.
            if arguments.count == 2, resolveProvider(arguments[0]) != nil {
                exit(performSwitch(providerInput: arguments[0], targetInput: arguments[1]))
            }
            writeError("Unknown command '\(command)'. Run 'ai-fleet help' for usage.\n")
            exit(2)
        }
    }

    private static func printUsage() {
        print("""
        Usage:
          ai-fleet status                        Show current and available accounts per provider
          ai-fleet use <provider> <account>      Switch default account for next launches
          ai-fleet <provider> <account>          Shorthand for 'ai-fleet use'

        Providers: codex, claude, agy (antigravity), kimi
        Account:   Greek badge (α/β), letter (a/b), name (alpha/beta), number (1/2), email, or account name
        """)
    }

    private static func printStatus() {
        let accounts = AccountStore.shared
        let codex = CodexMonitoringStore.shared
        let launch = ProviderLaunchStore.shared
        let providers = ["codex", "claude", AntigravityProfile.providerID, "kimi"]
        var printedAny = false

        for providerID in providers {
            let linked = accounts.visibleAccounts.filter { $0.connection(for: providerID) != nil }
            guard !linked.isEmpty else { continue }
            printedAny = true
            let name = ProviderCatalog.definition(for: providerID)?.name ?? providerID
            let selectedID: String? = providerID == "codex" ? codex.nextLaunchAccountID : launch.selected[providerID]
            let rows = linked.map { account -> String in
                let marker = account.id == selectedID ? "→" : " "
                let label = account.email.isEmpty ? account.name : account.email
                return "  \(marker) \(account.badge)  \(label)"
            }
            print("\(name):")
            for row in rows { print(row) }
        }
        if !printedAny {
            print("No accounts configured in AI Fleet yet.")
        }
    }

    private static func performSwitch(providerInput: String, targetInput: String) -> Int32 {
        guard let providerID = resolveProvider(providerInput) else {
            writeError("Unsupported provider '\(providerInput)'. Choose codex, claude, agy, or kimi.\n")
            return 2
        }
        let accounts = AccountStore.shared
        let linked = accounts.visibleAccounts.filter { $0.connection(for: providerID) != nil }
        guard let account = resolveAccount(targetInput, in: linked) else {
            let available = linked.map { "\($0.badge) (\($0.email.isEmpty ? $0.name : $0.email))" }.joined(separator: ", ")
            let hint = available.isEmpty ? "No accounts linked for \(providerID)." : "Available: \(available)"
            writeError("Could not match account '\(targetInput)' for \(providerID). \(hint)\n")
            return 1
        }

        let name = ProviderCatalog.definition(for: providerID)?.name ?? providerID
        let displayEmail = account.email.isEmpty ? account.name : account.email

        if providerID == "codex" {
            let store = CodexMonitoringStore.shared
            store.switchAccount(account, interactive: false)
            if let error = store.error {
                writeError("AI Fleet: \(error)\n")
                return 1
            }
        } else if providerID == AntigravityProfile.providerID {
            let store = ProviderLaunchStore.shared
            do {
                try store.switchAntigravityLogin(to: account, accounts: accounts.accounts)
            } catch {
                writeError("AI Fleet: \(error.localizedDescription)\n")
                return 1
            }
        } else {
            let store = ProviderLaunchStore.shared
            let home = FileManager.default.homeDirectoryForCurrentUser
            do {
                guard ProviderTerminalLaunch.nativeExecutable(providerID, environment: ProcessInfo.processInfo.environment) != nil else {
                    throw ProviderTerminalLaunch.Failure.missingCLI(providerID)
                }
                let existing = store.profile(providerID, accountID: account.id)
                let profile = existing ?? ProviderLaunchProfile(providerID: providerID, accountID: account.id,
                                                               email: account.email, native: true)
                let transition = try ProviderTransitionLock(provider: providerID, home: home, exclusive: true)
                defer { withExtendedLifetime(transition) {} }
                try ProviderTerminalLaunch.choose(profile, home: home)
                store.recordExternalSelection(profile, isNew: existing == nil)
            } catch {
                writeError("AI Fleet: \(error.localizedDescription)\n")
                return 1
            }
        }

        DistributedNotificationCenter.default().postNotificationName(.fleetSelectionChanged, object: nil, userInfo: nil, deliverImmediately: true)
        print("\(name) → \(account.badge) (\(displayEmail))")
        return 0
    }

    private static func writeError(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }
}
