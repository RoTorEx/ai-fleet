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

    /// Matches what the person typed against the accounts that hold a login for the provider.
    /// A badge (Greek letter, Latin letter, Greek name or number) only ever means that badge: when
    /// no candidate carries it there is no match, and it is never read as the start of an email.
    static func resolveAccount(_ query: String, in candidates: [FleetAccount], allowEmail: Bool = true) -> FleetAccount? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        // 1. Exact ID or exact Greek badge.
        if let match = candidates.first(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame || $0.badge == trimmed }) {
            return match
        }
        // 2. ASCII alias / Greek name / 1-based position (a/alpha/1 -> α, b/beta/2 -> β, ...).
        if let entry = badgeAliases.first(where: { $0.names.contains(lower) }) {
            return candidates.first { $0.badgeIndex == entry.index }
        }
        // A single character is too little to name anything but a badge.
        guard trimmed.count > 1 else { return nil }
        // 3. Exact email or name (case-insensitive).
        if allowEmail {
            let exactEmail = candidates.filter { !$0.email.isEmpty && $0.email.caseInsensitiveCompare(trimmed) == .orderedSame }
            if exactEmail.count == 1 { return exactEmail[0] }
        }
        let exactName = candidates.filter { !$0.name.isEmpty && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
        if exactName.count == 1 { return exactName[0] }
        // 4. Unique email prefix match (e.g. "work@" or "alex").
        guard allowEmail else { return nil }
        let prefixMatches = candidates.filter { $0.email.lowercased().hasPrefix(lower) }
        if prefixMatches.count == 1 { return prefixMatches[0] }
        return nil
    }

    /// The accounts a person can choose from, as the menu names them.
    static func choices(_ candidates: [FleetAccount]) -> String {
        candidates.map { "\($0.badge) \($0.menuTitle)" }.joined(separator: ", ")
    }

    /// What one command line asks for. Parsing changes nothing, so it can be tested as is.
    enum Command: Equatable {
        case help
        case status(json: Bool, emails: Bool)
        case switches(json: Bool)
        case use(provider: String, account: String)
        /// Nothing runs: the message goes to standard error and the command exits with 2.
        case refused(String)
    }

    static func parse(_ arguments: [String]) -> Command {
        let command = arguments.first?.lowercased() ?? "status"
        let rest = Array(arguments.dropFirst())
        switch command {
        case "help", "-h", "--help":
            return .help
        case "status", "list", "ls":
            if let unknown = rest.first(where: { !["--json", "--emails"].contains($0) }) {
                return .refused("Unknown option '\(unknown)' for 'ai-fleet \(command)'. It accepts --json and --emails.")
            }
            return .status(json: rest.contains("--json"), emails: rest.contains("--emails"))
        case "switches":
            if let unknown = rest.first(where: { $0 != "--json" }) {
                return .refused("Unknown option '\(unknown)' for 'ai-fleet switches'. It accepts --json.")
            }
            return .switches(json: rest.contains("--json"))
        case "use", "switch":
            guard rest.count == 2, !rest.contains(where: { $0.hasPrefix("-") }) else {
                return .refused("Usage: ai-fleet use <codex|claude|agy|kimi> <badge|name|email>")
            }
            return .use(provider: rest[0], account: rest[1])
        default:
            // Shorthand: `ai-fleet codex b` works like `ai-fleet use codex b`.
            if arguments.count == 2, resolveProvider(arguments[0]) != nil, !arguments[1].hasPrefix("-") {
                return .use(provider: arguments[0], account: arguments[1])
            }
            return .refused("Unknown \(command.hasPrefix("-") ? "option" : "command") '\(command)'. Run 'ai-fleet help' for usage.")
        }
    }

    static func run(_ arguments: [String]) -> Never {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch parse(arguments) {
        case .help:
            printUsage()
            exit(0)
        case .status(let json, let emails):
            let report = statusReport(home: home, includeEmails: emails)
            print(json ? report.json() : report.text())
            exit(0)
        case .switches(let json):
            printSwitches(home: home, json: json)
            exit(0)
        case .use(let provider, let account):
            exit(performSwitch(providerInput: provider, targetInput: account, home: home))
        case .refused(let message):
            writeError(message + "\n")
            exit(2)
        }
    }

    private static func printUsage() {
        print("""
        Usage:
          ai-fleet status [--json] [--emails]    Accounts, vendors, limits, reset times and what new sessions use
          ai-fleet use <provider> <account>      Switch the account new sessions of a provider use
          ai-fleet <provider> <account>          Shorthand for 'ai-fleet use'
          ai-fleet switches [--json]             The local record of switches: when, from, to, how and who asked

        Providers: codex, claude, agy (antigravity), kimi
        Account:   Greek badge (α/β), letter (a/b), name (alpha/beta), number (1/2), account name, or email.
                   A badge always means that badge; without a clear match nothing is switched.
        A switch changes new sessions only. Running agents keep their accounts.
        Typed in your own terminal, a switch happens at once. Started by an agent or a script,
        it waits for your confirmation in AI Fleet.
        """)
    }

    /// The menu's rows for a command: accounts and the stored choice for new sessions are read now,
    /// limits and logins come from what the running app last saved.
    static func statusRows(home: URL, snapshot: FleetSnapshot?) -> [MenuAccountConnection] {
        let saved = Dictionary((snapshot?.rows ?? []).map { ($0.connection.statusID, $0.status) }, uniquingKeysWith: { first, _ in first })
        func unknown(_ providerID: String) -> ProviderStatus {
            ProviderCatalog.definition(for: providerID).map(LocalProviderAuth.unknown.status(for:))
                ?? ProviderStatus(id: providerID, name: providerID, state: .offline, detail: "", lastUpdated: nil)
        }
        let rows = menuProviderRows(accounts: AccountStore.shared.accounts, enabled: AppSettings.shared.isEnabled,
            global: { snapshot?.globals[$0] ?? unknown($0) }, statusForConnection: { saved[$0.statusID] },
            codex: CodexMonitoringStore.shared)
        // Codex limits live in the running app as well, so its rows take the saved status too.
        return rows.map { row in
            guard let status = saved[row.id] else { return row }
            return MenuAccountConnection(account: row.account, connection: row.connection, status: status,
                isSelected: status.authentication == .signedIn, isCurrentCLI: row.isCurrentCLI,
                usesAccountLogin: row.usesAccountLogin, isSetup: row.isSetup)
        }
    }

    static func statusReport(home: URL, includeEmails: Bool) -> FleetStatusReport {
        let snapshot = FleetSnapshot.read(home: home)
        return FleetStatusReport(connections: statusRows(home: home, snapshot: snapshot), asOf: snapshot?.generatedAt,
                                 live: snapshot?.isLive == true, includeEmails: includeEmails, emailAsTitle: true)
    }

    private static func printSwitches(home: URL, json: Bool) {
        let records = SwitchLog.read(home: home).suffix(50)
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            print((try? encoder.encode(Array(records))).flatMap { String(data: $0, encoding: .utf8) } ?? "[]")
            return
        }
        guard !records.isEmpty else { print("No switches recorded yet."); return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM HH:mm"
        for record in records {
            let name = ProviderCatalog.definition(for: record.provider)?.name ?? record.provider
            let asked = record.requester.map { requester -> String in
                let stated = requester.statedName.map { " calling itself “\($0)” (unconfirmed)" } ?? ""
                return "  asked by \(requester.processLine.isEmpty ? "unknown" : requester.processLine)\(stated)"
            } ?? ""
            print("\(formatter.string(from: record.at))  \(name): \(record.from?.title ?? "?") → \(record.to.title)"
                  + "  \(record.outcome.rawValue) via \(record.source.rawValue)\(asked)")
        }
    }

    private static func performSwitch(providerInput: String, targetInput: String, home: URL) -> Int32 {
        guard let providerID = resolveProvider(providerInput) else {
            writeError("Unsupported provider '\(providerInput)'. Choose codex, claude, agy, or kimi.\n")
            return 2
        }
        let accounts = AccountStore.shared
        let linked = accounts.visibleAccounts.filter { $0.connection(for: providerID) != nil }
        let name = ProviderCatalog.definition(for: providerID)?.name ?? providerID
        guard let account = resolveAccount(targetInput, in: linked) else {
            let hint = linked.isEmpty ? "No accounts hold a \(name) login." : "Choose one of: \(choices(linked))"
            writeError("No clear match for account '\(targetInput)' for \(name). Nothing was switched. \(hint)\n")
            return 1
        }

        let snapshot = FleetSnapshot.read(home: home)
        let live = snapshot?.isLive == true
        // A command that a program started does not switch by itself: the person confirms it in the app.
        if case .program(let program) = SwitchOrigin.ofThisProcess() {
            let result = requestSwitch(account, providerID: providerID, name: name, program: program, snapshot: snapshot,
                                       home: home, awaitDecision: { FleetMCP.wait(for: $0, home: home) })
            if result.code == 0 { print(result.text) } else { writeError(result.text + "\n") }
            return result.code
        }

        // The checks read what the running app observes. Without it, only an account whose own
        // profile is already saved can be chosen, because those checks then have nothing to verify.
        let unknown = ProviderCatalog.definition(for: providerID).map(LocalProviderAuth.unknown.status(for:))
        let observed = live ? snapshot?.rows.first { $0.account.id == account.id && $0.connection.providerID == providerID }?.status : nil
        if providerID != "codex", !live,
           providerID == AntigravityProfile.providerID || ProviderLaunchStore.shared.profile(providerID, accountID: account.id) == nil {
            writeError("AI Fleet is not running, so it cannot check whose \(name) login this is. Nothing was switched. Open AI Fleet and try again.\n")
            return 1
        }
        let label = FleetActions.switchAccount(account, providerID: providerID, observed: observed,
                                               global: live ? snapshot?.globals[providerID] ?? unknown : unknown,
                                               source: .cli, requester: .thisProcess(), home: home)
        guard label != nil else {
            let reason = FleetActions.switchFailure(providerID: providerID) ?? "AI Fleet is busy with another operation."
            writeError("AI Fleet: \(reason) Nothing was switched.\n")
            return 1
        }

        DistributedNotificationCenter.default().postNotificationName(.fleetSelectionChanged, object: nil, userInfo: nil, deliverImmediately: true)
        print("\(name) → \(account.badge) \(account.menuTitle)")
        print("New \(name) sessions use this account. Running agents keep their accounts.")
        return 0
    }

    /// Hands a switch to the running app, which asks the person unless they chose there not to be
    /// asked, and waits for the answer. Nothing is switched in this process.
    static func requestSwitch(_ account: FleetAccount, providerID: String, name: String, program: String,
                              snapshot: FleetSnapshot?, home: URL,
                              awaitDecision: (SwitchRequest) -> SwitchDecision?) -> (code: Int32, text: String) {
        let why = "This switch was started by \(program), not typed in your own terminal, so AI Fleet asks the person first."
        guard let snapshot, snapshot.isLive else {
            return (1, "\(why) AI Fleet is not running, so nobody can confirm. Nothing was switched.")
        }
        let title = SwitchRecord.Party(account).title
        if snapshot.rows.contains(where: { $0.account.id == account.id && $0.connection.providerID == providerID && $0.isCurrentCLI == true }) {
            return (0, "New \(name) sessions already use \(title). Nothing was switched.")
        }
        let request = SwitchRequest(provider: providerID, accountID: account.id, statedName: nil, source: .cli)
        do {
            try SwitchRequests.submit(request, home: home)
        } catch {
            return (1, "The request could not be handed to AI Fleet: \(error.localizedDescription) Nothing was switched.")
        }
        writeError("\(why) Waiting for the answer in AI Fleet…\n")
        let decision = awaitDecision(request)
        SwitchRequests.discard(request.id, home: home)
        guard let decision else { return (1, "Not switched: nobody answered in AI Fleet in time.") }
        switch decision.outcome {
        case .switched: return (0, "\(name) → \(title)\n\(decision.message)")
        case .declined, .expired, .failed: return (1, "Not switched: \(decision.message)")
        }
    }

    private static func writeError(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }
}
