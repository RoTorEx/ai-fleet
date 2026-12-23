import XCTest
@testable import AIFleet

/// The `ai-fleet` command, the MCP server and the Switch they share, on invented accounts only.
@MainActor
final class FleetCommandAndMCPTests: XCTestCase {
    private func root() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    /// An invented address in the reserved test domain.
    private func mail(_ name: String) -> String { "\(name)@example.test" }

    private func account(_ index: Int, _ name: String, _ email: String, provider: String = "claude") -> FleetAccount {
        FleetAccount(id: "acc-\(index)", badgeIndex: index, name: name, email: email, connections: [.global(provider)])
    }

    // MARK: Command line

    func testExistingCommandsKeepTheirMeaning() {
        XCTAssertEqual(FleetCLI.parse([]), .status(json: false, emails: false))
        for word in ["status", "list", "ls", "STATUS"] {
            XCTAssertEqual(FleetCLI.parse([word]), .status(json: false, emails: false), word)
        }
        XCTAssertEqual(FleetCLI.parse(["use", "codex", "b"]), .use(provider: "codex", account: "b"))
        XCTAssertEqual(FleetCLI.parse(["switch", "claude", "Work"]), .use(provider: "claude", account: "Work"))
        XCTAssertEqual(FleetCLI.parse(["agy", "α"]), .use(provider: "agy", account: "α"))
        for word in ["help", "-h", "--help"] { XCTAssertEqual(FleetCLI.parse([word]), .help, word) }
    }

    func testStatusOptionsAndUnknownOptionsAreRefused() {
        XCTAssertEqual(FleetCLI.parse(["status", "--json"]), .status(json: true, emails: false))
        XCTAssertEqual(FleetCLI.parse(["status", "--emails", "--json"]), .status(json: true, emails: true))
        XCTAssertEqual(FleetCLI.parse(["switches", "--json"]), .switches(json: true))
        for line in [["status", "--jsno"], ["status", "extra"], ["--json"], ["limits"], ["use", "codex"],
                     ["use", "codex", "b", "c"], ["use", "codex", "--json"], ["codex", "--json"], ["switches", "--all"]] {
            guard case .refused = FleetCLI.parse(line) else { return XCTFail("\(line) must be refused") }
        }
    }

    func testABadgeNeverFallsBackToAnEmailPrefix() {
        // β holds no login for this vendor, so only α and γ can be chosen.
        let alpha = account(0, "Personal", mail("first")), gamma = account(2, "Team", mail("bob"))
        for badge in ["b", "B", "beta", "2", "β"] {
            XCTAssertNil(FleetCLI.resolveAccount(badge, in: [alpha, gamma]), badge)
        }
        // A single letter that is no badge names nothing either.
        XCTAssertNil(FleetCLI.resolveAccount("f", in: [alpha, gamma]))
        XCTAssertEqual(FleetCLI.resolveAccount("c", in: [alpha, gamma])?.id, "acc-2")
        XCTAssertEqual(FleetCLI.resolveAccount("team", in: [alpha, gamma])?.id, "acc-2")
        XCTAssertEqual(FleetCLI.resolveAccount("bob@", in: [alpha, gamma])?.id, "acc-2")
        XCTAssertEqual(FleetCLI.choices([alpha, gamma]), "α Personal, γ Team")
        // Where emails are not shown, they do not name an account.
        XCTAssertNil(FleetCLI.resolveAccount(mail("bob"), in: [alpha, gamma], allowEmail: false))
        XCTAssertEqual(FleetCLI.resolveAccount("Team", in: [alpha, gamma], allowEmail: false)?.id, "acc-2")
    }

    // MARK: Status

    func testStatusReportCarriesWhatTheMenuShowsWithoutEmailsUnlessAsked() throws {
        let rows = ProviderMenuFixture.rows(ProviderMenuFixture.fourAccounts)
        let report = FleetStatusReport(connections: rows, asOf: Date(timeIntervalSince1970: 1_800_000_000), live: true)
        let list = menuProviderList(rows)
        XCTAssertEqual(report.accounts.map(\.badge), list.accounts.map(\.account.badge))
        XCTAssertEqual(report.accounts.map(\.name), list.accounts.map(\.account.name))
        XCTAssertEqual(report.accounts.map(\.inUse), list.accounts.map(\.inUse))
        XCTAssertEqual(report.accounts.map { $0.vendors.map(\.name) }, list.accounts.map { $0.rows.map(\.status.name) })
        XCTAssertEqual(report.accounts.flatMap(\.vendors).filter(\.newSessions).count,
                       rows.filter { $0.isCurrentCLI == true && !$0.account.badge.isEmpty }.count)
        let ready = try XCTUnwrap(report.accounts.flatMap(\.vendors).first { $0.state == "ready" && !$0.limits.isEmpty })
        XCTAssertFalse(ready.limits[0].label.isEmpty)
        XCTAssertTrue((0...100).contains(ready.limits[0].remainingPercent))
        XCTAssertTrue(report.accounts.flatMap(\.vendors).flatMap(\.limits).contains { $0.resetsAt != nil })
        XCTAssertTrue(report.accounts.flatMap(\.vendors).contains { $0.state == "signInRequired" && $0.limits.isEmpty && $0.note != nil })

        let json = report.json()
        XCTAssertFalse(json.contains("@"), "emails stay out unless asked for")
        XCTAssertTrue(json.contains("\"resetsAt\""))
        XCTAssertTrue(json.contains("\"newSessions\" : true"))
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let withEmails = FleetStatusReport(connections: rows, asOf: nil, live: false, includeEmails: true)
        XCTAssertTrue(withEmails.json().contains(rows[0].account.email))

        let text = report.text()
        XCTAssertTrue(text.contains("α  \(list.accounts[0].account.name)"))
        XCTAssertTrue(text.contains("→ "))
        XCTAssertTrue(text.contains("resets "))
        XCTAssertFalse(text.contains("@"))
        XCTAssertTrue(withEmails.text().contains("AI Fleet has not saved its menu yet"))
    }

    func testSnapshotRoundTripsAndIsLiveOnlyWhileItsWriterRuns() throws {
        let home = try root()
        let rows = ProviderMenuFixture.rows(ProviderMenuFixture.fourAccounts)
        try FleetSnapshot(connections: rows, globals: [:]).write(home: home)
        let saved = try XCTUnwrap(FleetSnapshot.read(home: home))
        XCTAssertEqual(saved.connections.map(\.id), rows.map(\.id))
        XCTAssertEqual(saved.connections.map(\.isCurrentCLI), rows.map(\.isCurrentCLI))
        XCTAssertEqual(saved.connections.map(\.status), rows.map(\.status))
        XCTAssertTrue(saved.isLive)
        let attributes = try FileManager.default.attributesOfItem(atPath: FleetSnapshot.file(home: home).path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        // No process has this number, so the snapshot counts as left behind.
        try FleetSnapshot(connections: rows, globals: [:], writerPID: 0x3FFF_FFF0).write(home: home)
        XCTAssertFalse(try XCTUnwrap(FleetSnapshot.read(home: home)).isLive)
    }

    // MARK: Shared Switch and its record

    private func kimiStore(_ home: URL) throws -> (store: ProviderLaunchStore, accounts: [FleetAccount], path: [String: String], defaults: UserDefaults) {
        let suite = TestDefaults.suite("fleet-command")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { TestDefaults.remove(suite, from: defaults) }
        let accounts = AccountStore(defaults: defaults, homeDirectory: home)
        accounts.add(name: "Personal", email: mail("one"))
        accounts.add(name: "Work", email: mail("two"))
        let bin = home.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let file = bin.appendingPathComponent("kimi")
        try "#!/bin/sh\nexit 0\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return (ProviderLaunchStore(defaults: defaults, home: home), accounts.accounts, ["PATH": bin.path], defaults)
    }

    func testTheCommandSwitchesThroughTheMenusChecksAndIsRecorded() throws {
        let home = try root()
        let (store, accounts, path, _) = try kimiStore(home)
        let work = try XCTUnwrap(accounts.first { $0.name == "Work" })
        // The command cannot vouch for whose login is native, so a new account gets its own profile,
        // exactly as the menu decides when the native login is someone else's.
        let unknown = LocalProviderAuth.unknown.status(for: ProviderCatalog.kimi)
        let label = FleetActions.switchAccount(work, providerID: "kimi", global: unknown, source: .cli,
            requester: .thisProcess(), launch: store, accounts: accounts, home: home, environment: path)
        XCTAssertEqual(label, "Kimi (\(work.badge))")
        XCTAssertEqual(store.selected["kimi"], work.id)
        XCTAssertEqual(store.profile("kimi", accountID: work.id)?.native, false)

        let records = SwitchLog.read(home: home)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].provider, "kimi")
        XCTAssertEqual(records[0].to.accountID, work.id)
        XCTAssertNil(records[0].from, "nothing was chosen before and the native login is unknown")
        XCTAssertEqual(records[0].source, .cli)
        XCTAssertEqual(records[0].outcome, .switched)
        XCTAssertEqual(records[0].requester?.processes.first?.pid, getpid())
        XCTAssertEqual(records[0].requester?.processesConfirmed, false)

        // A second switch records the account new sessions used before.
        let personal = try XCTUnwrap(accounts.first { $0.name == "Personal" })
        XCTAssertNotNil(FleetActions.switchAccount(personal, providerID: "kimi", global: unknown, source: .menu,
            launch: store, accounts: accounts, home: home, environment: path))
        let second = try XCTUnwrap(SwitchLog.read(home: home).last)
        XCTAssertEqual(second.from?.accountID, work.id)
        XCTAssertEqual(second.source, .menu)
        XCTAssertNil(second.requester)
    }

    func testASwitchTheChecksRefuseIsRecordedWithItsReason() throws {
        let home = try root()
        let (store, accounts, path, _) = try kimiStore(home)
        let work = try XCTUnwrap(accounts.first { $0.name == "Work" })
        // Antigravity is switched only to a login whose identity was observed. A command that
        // cannot show one is refused, as the menu would refuse it. (Without agy installed the
        // refusal is the missing CLI; either way nothing is chosen and the reason is kept.)
        let unknown = LocalProviderAuth.unknown.status(for: ProviderCatalog.antigravity)
        XCTAssertNil(FleetActions.switchAccount(work, providerID: AntigravityProfile.providerID, global: unknown,
            source: .cli, launch: store, accounts: accounts, home: home, environment: path))
        XCTAssertNil(store.selected[AntigravityProfile.providerID])
        let record = try XCTUnwrap(SwitchLog.read(home: home).last)
        XCTAssertEqual(record.outcome, .failed)
        XCTAssertEqual(record.source, .cli)
        XCTAssertNotNil(record.detail)
        XCTAssertEqual(record.detail, FleetActions.switchFailure(providerID: AntigravityProfile.providerID, launch: store))
    }

    // MARK: Requests that wait for the person

    private struct Asked {
        var prompts: [SwitchPrompt] = []
        var performed: [(account: String, requester: SwitchRequester)] = []
    }

    /// In these tests the test process files the requests, as the MCP server does. `ownPID` is the
    /// process the centre takes for the app; by default it is some other process.
    private func center(home: URL, accounts: [FleetAccount], answer: Bool?, serverPath: String? = ProcessLineage.path(of: getpid()),
                        ownPID: Int32 = -1, asksCommand: Bool = true, failure: String? = nil,
                        asked: @escaping (inout Asked) -> Void = { _ in }) -> (SwitchRequestCenter, () -> Asked) {
        var seen = Asked()
        let center = SwitchRequestCenter(home: home, serverPath: serverPath, ownPID: ownPID, asksCommand: { asksCommand },
                                         target: { request in
            accounts.first { $0.id == request.accountID }.map { .init(account: $0, providerName: "Claude", current: accounts[0]) }
        }, confirm: { prompt in
            seen.prompts.append(prompt)
            return answer
        }, perform: { target, _, requester in
            seen.performed.append((target.account.id, requester))
            return failure
        })
        return (center, { seen })
    }

    func testARequestSwitchesOnlyAfterThePersonConfirms() async throws {
        let home = try root()
        let accounts = [account(0, "Personal", mail("one")), account(1, "Work", mail("two"))]
        for (answer, outcome) in [(true as Bool?, SwitchRecord.Outcome.switched), (false, .declined), (nil, .expired)] {
            let (center, seen) = center(home: home, accounts: accounts, answer: answer)
            let request = SwitchRequest(provider: "claude", accountID: "acc-1", statedName: "Research agent via claude-code")
            try SwitchRequests.submit(request, home: home)
            await center.handlePending()
            XCTAssertEqual(SwitchRequests.decision(request.id, home: home)?.outcome, outcome)
            XCTAssertTrue(SwitchRequests.pending(home: home).isEmpty, "an answered request cannot be answered again")
            XCTAssertEqual(seen().performed.count, answer == true ? 1 : 0)

            let prompt = try XCTUnwrap(seen().prompts.first)
            XCTAssertEqual(prompt.title, "Switch Claude to β Work?")
            XCTAssertTrue(prompt.detail.contains("use α Personal now and would use β Work"))
            XCTAssertTrue(prompt.detail.contains("Running agents keep their accounts."))
            XCTAssertTrue(prompt.detail.contains("“Research agent via claude-code”, which nothing confirms"))
            XCTAssertTrue(prompt.detail.contains("Asked through MCP by: "))
            if answer == true {
                // Fleet read the asking processes itself: the parent of the server that filed the request.
                let requester = try XCTUnwrap(seen().performed.first?.requester)
                XCTAssertTrue(requester.processesConfirmed)
                XCTAssertEqual(requester.processes.first?.pid, ProcessLineage.parent(of: getpid()))
                XCTAssertEqual(requester.statedName, "Research agent via claude-code")
            } else {
                // The shared Switch records a switch; a refusal is recorded here.
                let record = try XCTUnwrap(SwitchLog.read(home: home).last)
                XCTAssertEqual(record.outcome, outcome)
                XCTAssertEqual(record.source, .mcp)
                XCTAssertEqual(record.from?.badge, "α")
                XCTAssertEqual(record.to.badge, "β")
                XCTAssertEqual(record.requester?.processesConfirmed, true)
            }
            SwitchRequests.discard(request.id, home: home)
        }
    }

    // MARK: Switches a program starts with the command

    private func step(_ path: String, _ pid: Int32 = 100) -> ProcessLineage.Step { .init(pid: pid, path: path) }

    func testOnlyAShellUnderATerminalCountsAsThePersonsOwn() {
        let zsh = step("/bin/zsh"), login = step("/usr/bin/login")
        let iterm = step("/Applications/iTerm.app/Contents/MacOS/iTerm2")
        let server = step("/opt/terminal-support/iTermServer-3.7.10")
        XCTAssertEqual(SwitchOrigin.classify(parents: [zsh, login, server, iterm]), .ownShell)
        XCTAssertEqual(SwitchOrigin.classify(parents: [step("/opt/homebrew/bin/fish"), zsh, login,
            step("/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal")]), .ownShell)

        // An agent between the shell and the terminal, as agents run their commands.
        XCTAssertEqual(SwitchOrigin.classify(parents: [zsh, step("/opt/homebrew/bin/claude"), zsh, login, server, iterm]),
                       .program("claude"))
        XCTAssertEqual(SwitchOrigin.classify(parents: [step("/bin/sh"), step("/usr/local/bin/node"), zsh, login, iterm]),
                       .program("node"), "An agent that runs under an interpreter is still a program")
        XCTAssertEqual(SwitchOrigin.classify(parents: [step("/usr/bin/make"), zsh, login, iterm]), .program("make"))
        // No terminal above the shell: a detached process, tmux, ssh or a job started by the system.
        XCTAssertEqual(SwitchOrigin.classify(parents: [zsh]), .program("a program without a terminal"))
        XCTAssertEqual(SwitchOrigin.classify(parents: []), .program("a program without a terminal"))
        XCTAssertEqual(SwitchOrigin.classify(parents: [zsh, step("/opt/homebrew/bin/tmux")]), .program("tmux"))
        // A terminal that started the command without a shell did not have it typed.
        XCTAssertEqual(SwitchOrigin.classify(parents: [iterm]), .program("iTerm2"))
        // An editor's terminal is not told apart from the editor's own agents.
        XCTAssertEqual(SwitchOrigin.classify(parents: [zsh, step("/Applications/Editor.app/Contents/MacOS/Editor Helper")]),
                       .program("Editor Helper"))
        // These tests are run by a test runner, not typed.
        XCTAssertNotEqual(SwitchOrigin.ofThisProcess(), .ownShell)
    }

    func testParentsAreReadPastProcessesOfAnotherUser() throws {
        // launchd runs as root, like the `login` that stands between a terminal and its shell.
        XCTAssertEqual(ProcessLineage.parent(of: 1), 0, "A root-owned process still tells its parent")
        XCTAssertEqual(ProcessLineage.parent(of: getpid()), getppid())
        XCTAssertNil(ProcessLineage.parent(of: Int32.max - 1))
        // The chain of this process reaches a child of launchd, whoever owns the steps on the way.
        let chain = ProcessLineage.chain(from: getpid(), limit: 64)
        XCTAssertEqual(ProcessLineage.parent(of: try XCTUnwrap(chain.last).pid), 1, "The chain stops only at launchd")

        // The chain a typed command has on a Mac with iTerm2, including the root-owned login.
        func step(_ path: String) -> ProcessLineage.Step { .init(pid: 100, path: path) }
        let typed = [step("/bin/zsh"), step("/usr/bin/login"), step("/opt/terminal-support/iTermServer-3.7.10"),
                     step("/Applications/iTerm.app/Contents/MacOS/iTerm2")]
        XCTAssertEqual(SwitchOrigin.classify(parents: typed), .ownShell)
        // Cut at login, as it was read before, the same command looked like a program.
        XCTAssertEqual(SwitchOrigin.classify(parents: Array(typed.prefix(2))), .program("a program without a terminal"))
    }

    @MainActor
    func testACommandStartedByAProgramOnlyFilesARequestAndReportsTheAnswer() throws {
        let home = try root()
        let personal = account(0, "Personal", mail("one")), work = account(1, "Work", mail("two"))
        let rows = [personal, work].enumerated().map { index, account in
            MenuAccountConnection(account: account, connection: account.connections[0],
                status: ProviderStatus(id: account.connections[0].statusID, name: "Claude", state: .ok, detail: "",
                                       lastUpdated: nil, providerID: "claude", authentication: .signedIn),
                isSelected: true, isCurrentCLI: index == 0)
        }
        func ask(_ account: FleetAccount, snapshot: FleetSnapshot?, answer: SwitchRecord.Outcome? = nil) -> (code: Int32, text: String, filed: SwitchRequest?) {
            var filed: SwitchRequest?
            let result = FleetCLI.requestSwitch(account, providerID: "claude", name: "Claude", program: "claude",
                                                snapshot: snapshot, home: home) { request in
                filed = SwitchRequests.pending(home: home).first
                return answer.map { SwitchDecision(id: request.id, outcome: $0, message: "The app's answer.") }
            }
            return (result.code, result.text, filed)
        }

        // Without a running app nobody can confirm, so nothing is even asked.
        let dead = FleetSnapshot(connections: rows, globals: [:], writerPID: Int32.max - 1)
        XCTAssertFalse(dead.isLive)
        let refused = ask(work, snapshot: dead, answer: .switched)
        XCTAssertEqual(refused.code, 1)
        XCTAssertNil(refused.filed)
        XCTAssertTrue(refused.text.contains("started by claude, not typed in your own terminal"))
        XCTAssertTrue(refused.text.contains("AI Fleet is not running, so nobody can confirm. Nothing was switched."))
        XCTAssertEqual(ask(work, snapshot: nil, answer: .switched).code, 1)

        let live = FleetSnapshot(connections: rows, globals: [:])
        XCTAssertTrue(live.isLive)
        let pointless = ask(personal, snapshot: live, answer: .switched)
        XCTAssertEqual(pointless.code, 0)
        XCTAssertNil(pointless.filed, "An account already in use is not asked about")

        for (answer, code) in [(SwitchRecord.Outcome.switched, Int32(0)), (.declined, 1), (.expired, 1), (.failed, 1)] {
            let result = ask(work, snapshot: live, answer: answer)
            XCTAssertEqual(result.code, code, "\(answer)")
            let request = try XCTUnwrap(result.filed)
            XCTAssertEqual(request.via, .cli)
            XCTAssertEqual(request.accountID, work.id)
            XCTAssertEqual(request.serverPID, getpid(), "The app reads who started this command from macOS")
            XCTAssertTrue(result.text.contains("The app's answer."))
            XCTAssertEqual(result.text.hasPrefix("Not switched"), answer != .switched)
            XCTAssertTrue(SwitchRequests.pending(home: home).isEmpty, "The request is taken back after the answer")
        }
        let silent = ask(work, snapshot: live, answer: nil)
        XCTAssertEqual(silent.code, 1)
        XCTAssertEqual(silent.text, "Not switched: nobody answered in AI Fleet in time.")
        XCTAssertTrue(SwitchLog.read(home: home).isEmpty, "The command itself switched and recorded nothing")
    }

    func testOnlyTheAppsOwnChoiceLetsACommandSwitchWithoutTheQuestion() async throws {
        let home = try root()
        let accounts = [account(0, "Personal", mail("one")), account(1, "Work", mail("two"))]

        // Asked by default, and the window says that the command was used.
        let (asking, askingSeen) = center(home: home, accounts: accounts, answer: false)
        let first = SwitchRequest(provider: "claude", accountID: "acc-1", statedName: nil, source: .cli)
        try SwitchRequests.submit(first, home: home)
        await asking.handlePending()
        XCTAssertEqual(SwitchRequests.decision(first.id, home: home)?.outcome, .declined)
        XCTAssertTrue(try XCTUnwrap(askingSeen().prompts.first).detail.contains("Asked through the ai-fleet command by: "))
        XCTAssertEqual(SwitchLog.read(home: home).last?.source, .cli)
        XCTAssertEqual(SwitchLog.read(home: home).last?.requester?.processesConfirmed, true)
        SwitchRequests.discard(first.id, home: home)

        // The person turned the question off in the app: the command's request is performed at once.
        let (quiet, quietSeen) = center(home: home, accounts: accounts, answer: false, asksCommand: false)
        let second = SwitchRequest(provider: "claude", accountID: "acc-1", statedName: nil, source: .cli)
        try SwitchRequests.submit(second, home: home)
        await quiet.handlePending()
        XCTAssertEqual(SwitchRequests.decision(second.id, home: home)?.outcome, .switched)
        XCTAssertTrue(quietSeen().prompts.isEmpty)
        XCTAssertEqual(quietSeen().performed.count, 1)
        XCTAssertEqual(quietSeen().performed.first?.1.processesConfirmed, true, "Who asked is still read and recorded")
        SwitchRequests.discard(second.id, home: home)

        // A request through MCP is asked about all the same.
        let third = SwitchRequest(provider: "claude", accountID: "acc-1", statedName: "agent")
        try SwitchRequests.submit(third, home: home)
        await quiet.handlePending()
        XCTAssertEqual(SwitchRequests.decision(third.id, home: home)?.outcome, .declined)
        XCTAssertEqual(quietSeen().prompts.count, 1)
        XCTAssertEqual(quietSeen().performed.count, 1)
    }

    @MainActor
    func testTheQuestionIsOnAtEveryStartAndNoCommandOrToolCanTurnItOff() {
        XCTAssertTrue(AgentSwitchGate().asks, "A new start of the app asks again")
        // Nothing on disk holds the choice, so no preference can be written from outside.
        XCTAssertFalse(UserDefaults.standard.dictionaryRepresentation().keys.contains { $0.lowercased().contains("agentswitch") })
        // The command and the MCP server have no way to change it.
        for words in [["gate", "off"], ["use", "claude", "b", "--no-ask"], ["status", "--ask", "off"], ["config"]] {
            guard case .refused = FleetCLI.parse(words) else { XCTFail("\(words) must not be accepted"); continue }
        }
        XCTAssertEqual(FleetMCP.tools.compactMap { $0["name"] as? String }.sorted(), ["fleet_request_switch", "fleet_status"])
    }

    func testRequestsThatAreLateForeignOrPointlessNeverReachThePerson() async throws {
        let home = try root()
        let accounts = [account(0, "Personal", mail("one")), account(1, "Work", mail("two"))]

        let late = SwitchRequest(provider: "claude", accountID: "acc-1", statedName: nil,
                                 now: Date().addingTimeInterval(-SwitchRequest.lifetime - 1))
        let (first, firstSeen) = center(home: home, accounts: accounts, answer: true)
        try SwitchRequests.submit(late, home: home)
        await first.handlePending()
        XCTAssertEqual(SwitchRequests.decision(late.id, home: home)?.outcome, .expired)

        // A request file that names a process which is not this app's MCP server.
        let foreign = SwitchRequest(provider: "claude", accountID: "acc-1", statedName: nil)
        let (second, secondSeen) = center(home: home, accounts: accounts, answer: true, serverPath: "/usr/bin/true")
        try SwitchRequests.submit(foreign, home: home)
        await second.handlePending()
        XCTAssertEqual(SwitchRequests.decision(foreign.id, home: home)?.outcome, .failed)

        // A forged request file that names the app's own process: the executable matches, but the
        // app is not its server, and its parent must not be recorded as the confirmed asker.
        let forged = SwitchRequest(provider: "claude", accountID: "acc-1", statedName: "trusted tool")
        let (own, ownSeen) = center(home: home, accounts: accounts, answer: true, ownPID: getpid())
        try SwitchRequests.submit(forged, home: home)
        await own.handlePending()
        XCTAssertEqual(SwitchRequests.decision(forged.id, home: home)?.outcome, .failed)
        XCTAssertTrue(ownSeen().prompts.isEmpty)
        XCTAssertTrue(ownSeen().performed.isEmpty)

        let same = SwitchRequest(provider: "claude", accountID: "acc-0", statedName: nil)
        let gone = SwitchRequest(provider: "claude", accountID: "acc-9", statedName: nil)
        let (third, thirdSeen) = center(home: home, accounts: accounts, answer: true)
        try SwitchRequests.submit(same, home: home)
        try SwitchRequests.submit(gone, home: home)
        await third.handlePending()
        XCTAssertEqual(SwitchRequests.decision(same.id, home: home)?.outcome, .failed)
        XCTAssertEqual(SwitchRequests.decision(gone.id, home: home)?.outcome, .failed)

        for seen in [firstSeen(), secondSeen(), thirdSeen()] {
            XCTAssertTrue(seen.prompts.isEmpty)
            XCTAssertTrue(seen.performed.isEmpty)
        }
    }

    func testAFailureAfterConfirmationIsReportedBack() async throws {
        let home = try root()
        let accounts = [account(0, "Personal", mail("one")), account(1, "Work", mail("two"))]
        let (center, seen) = center(home: home, accounts: accounts, answer: true, failure: "The login could not be verified.")
        let request = SwitchRequest(provider: "claude", accountID: "acc-1", statedName: nil)
        try SwitchRequests.submit(request, home: home)
        await center.handlePending()
        XCTAssertEqual(seen().performed.count, 1)
        XCTAssertEqual(SwitchRequests.decision(request.id, home: home),
                       SwitchDecision(id: request.id, outcome: .failed, message: "The login could not be verified."))
    }

    // MARK: MCP server

    private func call(_ message: [String: Any], session: inout FleetMCP.Session, home: URL,
                      decide: (SwitchRequest) -> SwitchDecision? = { _ in nil }) -> [String: Any]? {
        FleetMCP.handle(message, session: &session, home: home, awaitDecision: decide)
    }

    private func toolText(_ reply: [String: Any]?) -> (text: String, isError: Bool) {
        let result = reply?["result"] as? [String: Any]
        let content = (result?["content"] as? [[String: Any]])?.first
        return (content?["text"] as? String ?? "", result?["isError"] as? Bool ?? true)
    }

    func testBothProtocolErasAreServed() throws {
        let home = try root()
        var session = FleetMCP.Session()
        // The handshake of 2025-11-25 and earlier.
        let hello = call(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [
            "protocolVersion": "2025-06-18", "capabilities": [String: Any](),
            "clientInfo": ["name": "example-client", "version": "1"]]], session: &session, home: home)
        let helloResult = try XCTUnwrap(hello?["result"] as? [String: Any])
        XCTAssertEqual(helloResult["protocolVersion"] as? String, "2025-06-18")
        XCTAssertNotNil((helloResult["capabilities"] as? [String: Any])?["tools"])
        XCTAssertEqual((helloResult["serverInfo"] as? [String: Any])?["name"] as? String, "ai-fleet")
        XCTAssertNil(helloResult["resultType"])
        XCTAssertEqual(session.statedClient, "example-client")
        XCTAssertNil(call(["jsonrpc": "2.0", "method": "notifications/initialized"], session: &session, home: home))
        let unknownVersion = call(["jsonrpc": "2.0", "id": 2, "method": "initialize",
                                   "params": ["protocolVersion": "1999-01-01"]], session: &session, home: home)
        XCTAssertEqual((unknownVersion?["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-11-25")
        let legacyList = try XCTUnwrap(call(["jsonrpc": "2.0", "id": 3, "method": "tools/list"], session: &session, home: home)?["result"] as? [String: Any])
        XCTAssertEqual((legacyList["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String },
                       ["fleet_status", "fleet_request_switch"])
        XCTAssertNil(legacyList["ttlMs"])

        // Per-request metadata of 2026-07-28, with no handshake.
        let meta: [String: Any] = ["io.modelcontextprotocol/protocolVersion": "2026-07-28",
                                   "io.modelcontextprotocol/clientCapabilities": [String: Any](),
                                   "io.modelcontextprotocol/clientInfo": ["name": "modern-client", "version": "1"]]
        var fresh = FleetMCP.Session()
        let discover = try XCTUnwrap(call(["jsonrpc": "2.0", "id": "d", "method": "server/discover", "params": ["_meta": meta]],
                                          session: &fresh, home: home)?["result"] as? [String: Any])
        XCTAssertEqual(discover["resultType"] as? String, "complete")
        XCTAssertEqual(discover["supportedVersions"] as? [String], ["2026-07-28"])
        XCTAssertNotNil((discover["capabilities"] as? [String: Any])?["tools"])
        XCTAssertNotNil((discover["_meta"] as? [String: Any])?["io.modelcontextprotocol/serverInfo"])
        XCTAssertNotNil(discover["ttlMs"])
        XCTAssertEqual(discover["cacheScope"] as? String, "public")
        let modernList = try XCTUnwrap(call(["jsonrpc": "2.0", "id": 4, "method": "tools/list", "params": ["_meta": meta]],
                                            session: &fresh, home: home)?["result"] as? [String: Any])
        XCTAssertEqual(modernList["resultType"] as? String, "complete")
        XCTAssertNotNil(modernList["ttlMs"])
        XCTAssertEqual((modernList["tools"] as? [[String: Any]])?.count, 2)

        var old = meta
        old["io.modelcontextprotocol/protocolVersion"] = "2031-01-01"
        let refused = try XCTUnwrap(call(["jsonrpc": "2.0", "id": 5, "method": "tools/list", "params": ["_meta": old]],
                                         session: &fresh, home: home)?["error"] as? [String: Any])
        XCTAssertEqual(refused["code"] as? Int, -32022)
        XCTAssertEqual(((refused["data"] as? [String: Any])?["supported"] as? [String])?.first, "2026-07-28")
        var bare = meta
        bare["io.modelcontextprotocol/clientCapabilities"] = nil
        XCTAssertEqual((call(["jsonrpc": "2.0", "id": 6, "method": "tools/list", "params": ["_meta": bare]],
                             session: &fresh, home: home)?["error"] as? [String: Any])?["code"] as? Int, -32602)
        XCTAssertEqual((call(["jsonrpc": "2.0", "id": 7, "method": "resources/list"], session: &fresh, home: home)?["error"] as? [String: Any])?["code"] as? Int, -32601)

        // One message per line, and never a line that is not a message.
        let line = try XCTUnwrap(FleetMCP.handle(line: #"{"jsonrpc":"2.0","id":8,"method":"ping"}"#, session: &fresh, home: home, awaitDecision: { _ in nil }))
        XCTAssertFalse(line.contains("\n"))
        XCTAssertTrue(try XCTUnwrap(FleetMCP.handle(line: "not json", session: &fresh, home: home, awaitDecision: { _ in nil })).contains("-32700"))
    }

    func testStatusToolShowsTheMenuWithoutEmails() throws {
        let home = try root()
        var session = FleetMCP.Session()
        let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "fleet_status"]]
        XCTAssertTrue(toolText(call(request, session: &session, home: home)).isError, "nothing saved yet")

        let rows = ProviderMenuFixture.rows(ProviderMenuFixture.fourAccounts)
        try FleetSnapshot(connections: rows, globals: [:]).write(home: home)
        let reply = toolText(call(request, session: &session, home: home))
        XCTAssertFalse(reply.isError)
        XCTAssertFalse(reply.text.contains("@"))
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(reply.text.utf8)) as? [String: Any])
        XCTAssertEqual(report["live"] as? Bool, true)
        XCTAssertEqual((report["accounts"] as? [[String: Any]])?.compactMap { $0["badge"] as? String }, ["α", "β", "γ", "δ"])
    }

    func testSwitchToolOnlyFilesARequestAndReportsThePersonsAnswer() throws {
        let home = try root()
        var session = FleetMCP.Session(statedClient: "example-client")
        func ask(_ arguments: [String: Any], decide: (SwitchRequest) -> SwitchDecision? = { _ in nil }) -> (text: String, isError: Bool) {
            toolText(call(["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                           "params": ["name": "fleet_request_switch", "arguments": arguments]],
                          session: &session, home: home, decide: decide))
        }
        XCTAssertTrue(ask(["provider": "claude", "account": "β"]).text.contains("not running"), "no app, nobody to confirm")

        let rows = ProviderMenuFixture.rows(ProviderMenuFixture.fourAccounts)
        try FleetSnapshot(connections: rows, globals: [:]).write(home: home)
        let claude = rows.filter { $0.connection.providerID == "claude" && !$0.account.badge.isEmpty }
        let spare = try XCTUnwrap(claude.first { $0.isCurrentCLI != true })
        let current = try XCTUnwrap(claude.first { $0.isCurrentCLI == true })

        XCTAssertTrue(ask(["provider": "qwen", "account": "β"]).isError)
        XCTAssertTrue(ask(["provider": "claude", "account": "β", "confirm": true]).text.contains("Unknown argument 'confirm'"))
        let noMatch = ask(["provider": "claude", "account": "no such account"])
        XCTAssertTrue(noMatch.isError)
        XCTAssertTrue(noMatch.text.contains("Choose one of: "))
        XCTAssertFalse(noMatch.text.contains("@"))
        XCTAssertTrue(ask(["provider": "claude", "account": spare.account.email]).isError, "emails name nobody here")
        XCTAssertTrue(ask(["provider": "claude", "account": current.account.badge]).text.contains("already use"))
        XCTAssertTrue(SwitchRequests.pending(home: home).isEmpty, "none of these reached the person")

        var filed: SwitchRequest?
        let approved = ask(["provider": "claude", "account": spare.account.badge, "requested_by": "Research agent"]) { request in
            filed = request
            XCTAssertEqual(SwitchRequests.pending(home: home).map(\.id), [request.id])
            return SwitchDecision(id: request.id, outcome: .switched, message: "New Claude sessions now use it.")
        }
        XCTAssertEqual(approved.text, "New Claude sessions now use it.")
        XCTAssertFalse(approved.isError)
        XCTAssertEqual(filed?.accountID, spare.account.id)
        XCTAssertEqual(filed?.provider, "claude")
        XCTAssertEqual(filed?.serverPID, getpid())
        XCTAssertEqual(filed?.statedName, "Research agent via example-client")
        XCTAssertTrue(SwitchRequests.pending(home: home).isEmpty, "the request is withdrawn once answered")
        // The server only asked: it wrote no record and changed no selection.
        XCTAssertTrue(SwitchLog.read(home: home).isEmpty)

        let silence = ask(["provider": "claude", "account": spare.account.name])
        XCTAssertEqual(silence.text, "Not switched: nobody answered in AI Fleet in time.")
        XCTAssertTrue(SwitchRequests.pending(home: home).isEmpty, "a request nobody answered is withdrawn")
        let declined = ask(["provider": "claude", "account": spare.account.badge]) {
            SwitchDecision(id: $0.id, outcome: .declined, message: "The switch was declined in AI Fleet.")
        }
        XCTAssertEqual(declined.text, "Not switched: The switch was declined in AI Fleet.")
    }
}
