import AppKit
import Foundation

/// How a Switch reached Fleet.
enum SwitchSource: String, Codable {
    case menu, cli, mcp
}

/// Who asked for a Switch.
struct SwitchRequester: Codable, Equatable {
    /// The name the asking program gave for itself. Nothing confirms it.
    var statedName: String?
    /// The asking process first, then the programs that started it.
    var processes: [ProcessLineage.Step]
    /// Fleet read `processes` from macOS itself; false when the asking program reported them.
    var processesConfirmed: Bool

    /// The process running this code and its parents, for a command that switches by itself.
    static func thisProcess() -> SwitchRequester {
        SwitchRequester(statedName: nil, processes: ProcessLineage.chain(from: getpid()), processesConfirmed: false)
    }

    var processLine: String {
        processes.map { "\(URL(fileURLWithPath: $0.path).lastPathComponent) (\($0.pid))" }.joined(separator: " ← ")
    }
}

/// One line of the local record of switches.
struct SwitchRecord: Codable, Equatable {
    struct Party: Codable, Equatable {
        let accountID: String
        let badge: String
        let name: String
        init(_ account: FleetAccount) {
            accountID = account.id; badge = account.badge; name = account.name
        }
        var title: String { [badge, name].filter { !$0.isEmpty }.joined(separator: " ") }
    }

    enum Outcome: String, Codable {
        case switched, failed, declined, expired
    }

    let at: Date
    let provider: String
    /// The account new sessions used before; nil when Fleet could not tell.
    let from: Party?
    let to: Party
    let source: SwitchSource
    let outcome: Outcome
    let detail: String?
    let requester: SwitchRequester?
}

/// The local record of every Switch: when, from, to, through what and who asked. No login data.
enum SwitchLog {
    static func file(home: URL) -> URL {
        FileSafety.support(home: home).appendingPathComponent("Switches/log.jsonl")
    }

    static func append(_ record: SwitchRecord, home: URL) {
        let file = file(home: home), folder = file.deletingLastPathComponent()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var line = try? encoder.encode(record) else { return }
        line.append(0x0A)
        do {
            try FileSafety.checkPath(folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileSafety.checkPath(file)
            if !FileManager.default.fileExists(atPath: file.path) {
                try FileSafety.atomicWrite(line, to: file, mode: 0o600)
                return
            }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } catch {
            // A record that cannot be written must not undo or block the Switch itself.
        }
    }

    static func read(home: URL) -> [SwitchRecord] {
        guard let text = ProviderFile.text(file(home: home), limit: 16_777_216) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").compactMap { try? decoder.decode(SwitchRecord.self, from: Data($0.utf8)) }
    }
}

/// A Switch that waits for the person at the app. The MCP server can only file one; it cannot answer it.
struct SwitchRequest: Codable, Equatable, Identifiable {
    static let lifetime: TimeInterval = 120

    let id: String
    let createdAt: Date
    let expiresAt: Date
    let provider: String
    let accountID: String
    /// The process that filed the request: the MCP server, or an `ai-fleet` command that a program
    /// started. The app reads who started it from macOS.
    let serverPID: Int32
    /// What the asking client called itself. Nothing confirms it.
    let statedName: String?
    /// How the request came in; a request without it came through MCP.
    private(set) var source: SwitchSource?

    var via: SwitchSource { source == .cli ? .cli : .mcp }

    init(provider: String, accountID: String, statedName: String?, source: SwitchSource = .mcp, now: Date = Date(),
         serverPID: Int32 = getpid()) {
        self.source = source
        id = UUID().uuidString
        createdAt = now
        expiresAt = now.addingTimeInterval(Self.lifetime)
        self.provider = provider
        self.accountID = accountID
        self.serverPID = serverPID
        self.statedName = statedName.map { String($0.prefix(80)) }
    }
}

struct SwitchDecision: Codable, Equatable {
    let id: String
    let outcome: SwitchRecord.Outcome
    let message: String
}

/// The folder through which the MCP server hands requests to the app. It lives under the app's own
/// support folder and its signal carries the bundle ID, so a preview build never reaches the installed app.
enum SwitchRequests {
    static func directory(home: URL) -> URL {
        FileSafety.support(home: home).appendingPathComponent("SwitchRequests", isDirectory: true)
    }
    static func requestFile(_ id: String, home: URL) -> URL { directory(home: home).appendingPathComponent("\(id).request.json") }
    static func decisionFile(_ id: String, home: URL) -> URL { directory(home: home).appendingPathComponent("\(id).decision.json") }
    static var signal: Notification.Name {
        Notification.Name((Bundle.main.bundleIdentifier ?? "dev.ai-fleet") + ".switchRequested")
    }

    private static func write<Value: Encodable>(_ value: Value, to file: URL, home: URL) throws {
        let folder = directory(home: home)
        try FileSafety.checkPath(folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileSafety.checkPath(file)
        try FileSafety.atomicWrite(JSONEncoder().encode(value), to: file, mode: 0o600)
    }

    static func submit(_ request: SwitchRequest, home: URL) throws {
        try write(request, to: requestFile(request.id, home: home), home: home)
        DistributedNotificationCenter.default().postNotificationName(signal, object: nil, userInfo: nil,
                                                                     deliverImmediately: true)
    }

    static func pending(home: URL) -> [SwitchRequest] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory(home: home).path)) ?? []
        return names.filter { $0.hasSuffix(".request.json") }.compactMap { name -> SwitchRequest? in
            let file = directory(home: home).appendingPathComponent(name)
            guard let data = ProviderFile.read(file, limit: 65_536),
                  let request = try? JSONDecoder().decode(SwitchRequest.self, from: data),
                  UUID(uuidString: request.id) != nil, name == "\(request.id).request.json" else {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            return request
        }.sorted { $0.createdAt < $1.createdAt }
    }

    static func decision(_ id: String, home: URL) -> SwitchDecision? {
        ProviderFile.read(decisionFile(id, home: home), limit: 65_536)
            .flatMap { try? JSONDecoder().decode(SwitchDecision.self, from: $0) }
    }

    /// The app's answer. The request is removed, so it can never be answered twice.
    static func answer(_ request: SwitchRequest, outcome: SwitchRecord.Outcome, message: String, home: URL) {
        try? FileManager.default.removeItem(at: requestFile(request.id, home: home))
        try? write(SwitchDecision(id: request.id, outcome: outcome, message: message),
                   to: decisionFile(request.id, home: home), home: home)
    }

    static func discard(_ id: String, home: URL) {
        try? FileManager.default.removeItem(at: requestFile(id, home: home))
        try? FileManager.default.removeItem(at: decisionFile(id, home: home))
    }
}

/// What the person sees before an asked-for Switch happens.
struct SwitchPrompt: Equatable {
    let title: String
    let detail: String
    let expiresAt: Date

    init(providerName: String, from: SwitchRecord.Party?, to: SwitchRecord.Party, requester: SwitchRequester,
         source: SwitchSource = .mcp, expiresAt: Date) {
        title = "Switch \(providerName) to \(to.title)?"
        let change = from.map { "New \(providerName) sessions use \($0.title) now and would use \(to.title)." }
            ?? "New \(providerName) sessions would use \(to.title)."
        let asker = requester.processes.isEmpty ? "The asking program could not be identified."
            : "Asked through \(source == .cli ? "the ai-fleet command" : "MCP") by: \(requester.processLine)."
        let name = requester.statedName.map { " It calls itself “\($0)”, which nothing confirms." } ?? ""
        detail = "\(change) Running agents keep their accounts.\n\n\(asker)\(name)"
        self.expiresAt = expiresAt
    }
}

/// Who started an `ai-fleet` command: the person at their own shell, or some program.
enum SwitchOrigin: Equatable {
    /// Only shells stand between the command and a terminal app: the person typed it.
    case ownShell
    /// The nearest program above the command that is neither a shell nor a terminal, or why none was found.
    case program(String)

    static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "dash", "ksh", "tcsh", "csh", "login"]
    static let terminals = ["iTerm.app", "Terminal.app", "Ghostty.app", "WezTerm.app", "kitty.app", "Alacritty.app", "Warp.app"]

    /// `parents` are the programs that started the command, nearest first, as macOS reports them.
    /// Anything unclear counts as a program: an agent, a script, or a shell with no terminal above it.
    static func classify(parents: [ProcessLineage.Step]) -> SwitchOrigin {
        var shellSeen = false
        for step in parents {
            let name = URL(fileURLWithPath: step.path).lastPathComponent
            if shells.contains(name) { shellSeen = true; continue }
            let isTerminal = name.hasPrefix("iTermServer")
                || terminals.contains { step.path.contains("/\($0)/Contents/MacOS/") }
            return isTerminal && shellSeen ? .ownShell : .program(name)
        }
        return .program("a program without a terminal")
    }

    /// The origin of the command running this code.
    static func ofThisProcess() -> SwitchOrigin {
        classify(parents: Array(ProcessLineage.chain(from: getpid(), limit: 12).dropFirst()))
    }
}

/// Whether a switch that a program starts with the `ai-fleet` command waits for the person.
/// The answer lives in the running app's memory only. No file or preference holds it, so nothing
/// outside the app can turn the question off, and every start of the app asks again.
@MainActor
final class AgentSwitchGate: ObservableObject {
    static let shared = AgentSwitchGate()
    @Published var asks = true
}

/// Shows requests filed by the MCP server, or by a command a program started, and performs only
/// those the person confirms.
@MainActor
final class SwitchRequestCenter {
    struct Target {
        let account: FleetAccount
        let providerName: String
        let current: FleetAccount?
    }

    private let home: URL
    /// The executable whose MCP server may file requests: this app's own.
    private let serverPath: String?
    /// The app's own process, which is never its MCP server.
    private let ownPID: Int32
    private let target: (SwitchRequest) -> Target?
    /// True to switch, false to decline, nil when the prompt ran out of time.
    private let confirm: (SwitchPrompt) async -> Bool?
    /// False once the person chose, in the app, not to be asked about switches from the command.
    /// Requests through MCP are always asked about.
    private let asksCommand: () -> Bool
    /// Performs the Switch; returns nil on success or the reason it failed.
    private let perform: (Target, SwitchRequest, SwitchRequester) -> String?
    private var observer: NSObjectProtocol?
    private var working = false

    init(home: URL, serverPath: String? = ProcessLineage.path(of: getpid()), ownPID: Int32 = getpid(),
         asksCommand: @escaping () -> Bool = { true },
         target: @escaping (SwitchRequest) -> Target?,
         confirm: @escaping (SwitchPrompt) async -> Bool?,
         perform: @escaping (Target, SwitchRequest, SwitchRequester) -> String?) {
        self.home = home; self.serverPath = serverPath; self.ownPID = ownPID
        self.asksCommand = asksCommand
        self.target = target; self.confirm = confirm; self.perform = perform
    }

    func start() {
        observer = DistributedNotificationCenter.default().addObserver(
            forName: SwitchRequests.signal, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.handlePending() }
        }
        Task { await handlePending() }
    }

    /// One request at a time, oldest first.
    func handlePending(now: () -> Date = Date.init) async {
        guard !working else { return }
        working = true
        defer { working = false }
        while let request = SwitchRequests.pending(home: home).first {
            await handle(request, now: now)
        }
    }

    private func handle(_ request: SwitchRequest, now: () -> Date) async {
        func record(_ outcome: SwitchRecord.Outcome, _ message: String, _ target: Target?, _ requester: SwitchRequester?) {
            if let target {
                SwitchLog.append(SwitchRecord(at: now(), provider: request.provider,
                    from: target.current.map(SwitchRecord.Party.init), to: .init(target.account), source: request.via,
                    outcome: outcome, detail: outcome == .switched ? nil : message, requester: requester), home: home)
            }
            SwitchRequests.answer(request, outcome: outcome, message: message, home: home)
        }
        guard request.expiresAt > now(), request.expiresAt <= request.createdAt.addingTimeInterval(SwitchRequest.lifetime + 1) else {
            return record(.expired, "The request ran out of time before it was shown.", nil, nil)
        }
        // Only this app's own MCP server or command may file a request, and Fleet reads who started it itself.
        // The app runs from the same executable as its server, so its own pid proves nothing:
        // a forged request naming it would show launchd as the confirmed asker.
        guard let serverPath, request.serverPID != ownPID,
              ProcessLineage.path(of: request.serverPID) == serverPath,
              let parent = ProcessLineage.parent(of: request.serverPID) else {
            return record(.failed, "The request did not come from AI Fleet's MCP server or command.", nil, nil)
        }
        let requester = SwitchRequester(statedName: request.statedName,
                                        processes: ProcessLineage.chain(from: parent), processesConfirmed: true)
        guard let target = target(request) else {
            return record(.failed, "The account or vendor of the request no longer exists.", nil, requester)
        }
        if target.current?.id == target.account.id {
            return record(.failed, "New \(target.providerName) sessions already use \(SwitchRecord.Party(target.account).title).",
                          nil, requester)
        }
        let prompt = SwitchPrompt(providerName: target.providerName, from: target.current.map(SwitchRecord.Party.init),
                                  to: .init(target.account), requester: requester, source: request.via,
                                  expiresAt: request.expiresAt)
        // The person may have chosen, in the app, not to be asked about switches from the command.
        let answer: Bool? = request.via == .cli && !asksCommand() ? true : await confirm(prompt)
        switch answer {
        case nil:
            record(.expired, "Nobody answered in time. Nothing was switched.", target, requester)
        case false?:
            record(.declined, "The switch was declined in AI Fleet. Nothing was switched.", target, requester)
        case true?:
            guard request.expiresAt > now() else {
                return record(.expired, "Nobody answered in time. Nothing was switched.", target, requester)
            }
            // The shared Switch writes its own record, so only the answer is left to give here.
            if let failure = perform(target, request, requester) {
                SwitchRequests.answer(request, outcome: .failed, message: failure, home: home)
            } else {
                SwitchRequests.answer(request, outcome: .switched, message:
                    "New \(target.providerName) sessions now use \(SwitchRecord.Party(target.account).title). "
                    + "Running agents keep their accounts.", home: home)
            }
        }
    }
}

extension SwitchRequestCenter {
    /// The running app: its accounts, the confirmation window and the shared Switch.
    static func forApp(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> SwitchRequestCenter {
        SwitchRequestCenter(home: home, asksCommand: { AgentSwitchGate.shared.asks }, target: { request in
            guard FleetMCP.switchProviders.contains(request.provider),
                  let account = AccountStore.shared.visibleAccounts.first(where: { $0.id == request.accountID }),
                  account.connection(for: request.provider) != nil else { return nil }
            return Target(account: account,
                          providerName: ProviderCatalog.definition(for: request.provider)?.name ?? request.provider,
                          current: FleetActions.launchAccount(providerID: request.provider,
                              accounts: AccountStore.shared.accounts,
                              global: StatusService.shared.status(for: request.provider)))
        }, confirm: SwitchConfirmationAlert.ask, perform: { target, request, requester in
            let service = StatusService.shared
            let rows = menuProviderRows(accounts: AccountStore.shared.accounts,
                enabled: AppSettings.shared.isEnabled, global: service.status(for:),
                statusForConnection: service.status(for:), codex: CodexMonitoringStore.shared)
            let observed = rows.first { $0.account.id == target.account.id && $0.connection.providerID == request.provider }?.status
            let label = FleetActions.switchAccount(target.account, providerID: request.provider, observed: observed,
                                                   source: request.via, requester: requester, home: home)
            // A switch from the command leaves refreshing to its caller, which here is the app.
            if label != nil, request.via == .cli { StatusService.shared.refresh() }
            return label == nil
                ? FleetActions.switchFailure(providerID: request.provider) ?? "AI Fleet is busy with another operation."
                : nil
        })
    }
}

/// The confirmation window. Its default button declines, so a stray Return never switches.
@MainActor
enum SwitchConfirmationAlert {
    static func ask(_ prompt: SwitchPrompt) async -> Bool? {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = prompt.title
        alert.informativeText = prompt.detail
        let decline = alert.addButton(withTitle: "Don’t Switch")
        let approve = alert.addButton(withTitle: "Switch")
        approve.keyEquivalent = ""
        // Keyboard focus starts on the declining button too, so neither Return nor Space switches.
        alert.window.initialFirstResponder = decline
        let timer = Timer(fire: prompt.expiresAt, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.abortModal() }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        NSApp.activate(ignoringOtherApps: true)
        alert.window.level = .floating
        switch alert.runModal() {
        case .alertFirstButtonReturn: return false
        case .alertSecondButtonReturn: return true
        default: return nil
        }
    }
}
