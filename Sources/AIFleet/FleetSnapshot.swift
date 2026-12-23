import Combine
import Darwin
import Foundation

/// A process and the programs that started it, as macOS reports them.
enum ProcessLineage {
    struct Step: Codable, Equatable {
        let pid: Int32
        let path: String
    }

    static func path(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    /// Read through sysctl, which also answers for another user's process. `login`, which stands
    /// between a terminal and its shell, runs as root, and `proc_pidinfo` refuses to describe it.
    static func parent(of pid: Int32) -> Int32? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    /// The process itself first, then its parents, up to `limit` steps. launchd is left out.
    static func chain(from pid: Int32, limit: Int = 6) -> [Step] {
        var steps: [Step] = []
        var current = pid
        while steps.count < limit, current > 1, let path = path(of: current) {
            steps.append(Step(pid: current, path: path))
            guard let next = parent(of: current), next != current else { break }
            current = next
        }
        return steps
    }
}

/// The rows of the Providers tab, saved by the running app for the `ai-fleet` command and the MCP
/// server. It holds what the menu shows and no token, key or login file.
struct FleetSnapshot: Codable {
    struct Row: Codable {
        let account: FleetAccount
        let connection: ProviderConnection
        let status: ProviderStatus
        let isCurrentCLI: Bool?
        let usesAccountLogin: Bool
        let isSetup: Bool
    }

    let generatedAt: Date
    let writerPID: Int32
    let writerPath: String
    let rows: [Row]
    /// The provider-wide status of each enabled provider, which the Switch checks read.
    let globals: [String: ProviderStatus]

    init(connections: [MenuAccountConnection], globals: [String: ProviderStatus], now: Date = Date(),
         writerPID: Int32 = getpid()) {
        generatedAt = now
        self.writerPID = writerPID
        writerPath = ProcessLineage.path(of: writerPID) ?? ""
        rows = connections.map {
            Row(account: $0.account, connection: $0.connection, status: $0.status, isCurrentCLI: $0.isCurrentCLI,
                usesAccountLogin: $0.usesAccountLogin, isSetup: $0.isSetup)
        }
        self.globals = globals
    }

    var connections: [MenuAccountConnection] {
        rows.map {
            MenuAccountConnection(account: $0.account, connection: $0.connection, status: $0.status,
                                  isSelected: $0.status.authentication == .signedIn, isCurrentCLI: $0.isCurrentCLI,
                                  usesAccountLogin: $0.usesAccountLogin, isSetup: $0.isSetup)
        }
    }

    /// The app that wrote the snapshot is still running, so it is what the menu shows now.
    /// A snapshot left by an app that has quit must not feed a Switch check.
    var isLive: Bool { !writerPath.isEmpty && ProcessLineage.path(of: writerPID) == writerPath }

    static func directory(home: URL) -> URL {
        FileSafety.support(home: home).appendingPathComponent("Status", isDirectory: true)
    }
    static func file(home: URL) -> URL { directory(home: home).appendingPathComponent("providers.json") }

    static func read(home: URL) -> FleetSnapshot? {
        guard let data = ProviderFile.read(file(home: home), limit: 8_388_608) else { return nil }
        return try? JSONDecoder().decode(FleetSnapshot.self, from: data)
    }

    func write(home: URL) throws {
        let folder = Self.directory(home: home)
        try FileSafety.checkPath(folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let file = Self.file(home: home)
        try FileSafety.checkPath(file)
        try FileSafety.atomicWrite(JSONEncoder().encode(self), to: file, mode: 0o600)
    }
}

/// Saves the snapshot whenever something the Providers tab shows has changed.
@MainActor
final class FleetSnapshotWriter {
    static let shared = FleetSnapshotWriter()
    private var observation: AnyCancellable?
    private var lastContent: Data?

    func start(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let changes: [AnyPublisher<Void, Never>] = [
            StatusService.shared.objectWillChange.eraseToAnyPublisher(),
            AccountStore.shared.objectWillChange.eraseToAnyPublisher(),
            CodexMonitoringStore.shared.objectWillChange.eraseToAnyPublisher(),
            ProviderLaunchStore.shared.objectWillChange.eraseToAnyPublisher(),
            AppSettings.shared.objectWillChange.eraseToAnyPublisher(),
        ]
        observation = Publishers.MergeMany(changes)
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
            .sink { [weak self] in self?.write(home: home) }
        write(home: home)
    }

    private func write(home: URL) {
        let service = StatusService.shared
        let rows = menuProviderRows(accounts: AccountStore.shared.accounts,
            enabled: AppSettings.shared.isEnabled, global: service.status(for:),
            statusForConnection: service.status(for:), codex: CodexMonitoringStore.shared)
        let enabled = ProviderCatalog.all.filter { AppSettings.shared.isEnabled($0.id) }
        let snapshot = FleetSnapshot(connections: rows,
            globals: Dictionary(uniqueKeysWithValues: enabled.map { ($0.id, service.status(for: $0.id)) }))
        // The time of writing alone is no reason to write again.
        let content = (try? JSONEncoder().encode(snapshot.rows)).map { rows in
            rows + ((try? JSONEncoder().encode(snapshot.globals.sorted { $0.key < $1.key }.map(\.value))) ?? Data())
        }
        guard content != lastContent else { return }
        do {
            try snapshot.write(home: home)
            lastContent = content
        } catch {
            lastContent = nil
        }
    }
}

/// The Providers tab as data: accounts, their vendors, limits, reset times and what new sessions use.
struct FleetStatusReport: Codable, Equatable {
    struct Limit: Codable, Equatable {
        let label: String
        let remainingPercent: Int
        let resetsAt: Date?
        /// `normal`, `low` (a quarter left or less) or `critical` (a tenth or less), as the menu colors it.
        let level: String
    }

    struct Vendor: Codable, Equatable {
        let provider: String
        let name: String
        /// `ready`, `signInRequired`, `unavailable` or `setup`.
        let state: String
        /// New sessions of this vendor start on this account.
        let newSessions: Bool
        /// The lowest quota among the accounts new sessions use: the menu's ↓.
        let lowestQuota: Bool
        let limits: [Limit]
        let oneTimeResets: Int?
        /// What the menu says in place of limits.
        let note: String?
    }

    struct Account: Codable, Equatable {
        let badge: String
        let name: String
        var email: String?
        let inUse: Bool
        let vendors: [Vendor]
    }

    /// When the app last saved what its menu shows; nil when it never did.
    let asOf: Date?
    /// The app is running, so limits and logins are current.
    let live: Bool
    let accounts: [Account]
    /// Vendors that are not connected to a labelled account yet.
    let unassigned: [Vendor]

    /// `emailAsTitle` names an account without a name by its email, as the menu does.
    init(connections: [MenuAccountConnection], asOf: Date?, live: Bool, includeEmails: Bool = false,
         emailAsTitle: Bool = false) {
        self.asOf = asOf
        self.live = live
        let list = menuProviderList(connections)
        let lowestID = lowestCurrentQuotaConnectionID(in: connections)
        func vendor(_ row: MenuAccountConnection) -> Vendor {
            let state = MenuConnectionState(status: row.status)
            let limits = row.status.limitWindows.map { window in
                Limit(label: window.quotaGroup != nil ? AntigravityUsage.compactMenuLabel(window.label) : window.label,
                      remainingPercent: Int(window.remainingPercent.rounded()), resetsAt: window.resetAt,
                      level: Self.level(window.remainingPercent))
            }
            return Vendor(provider: row.connection.providerID, name: row.status.name,
                          state: row.isSetup ? "setup" : state.available ? "ready"
                              : row.status.authentication.needsAccess ? "signInRequired" : "unavailable",
                          newSessions: row.isCurrentCLI == true, lowestQuota: row.id == lowestID,
                          limits: state.available ? limits : [],
                          oneTimeResets: state.available ? row.status.resetCredits?.availableCount : nil,
                          note: state.available && !limits.isEmpty ? nil : state.detail)
        }
        accounts = list.accounts.map { group in
            Account(badge: group.account.badge, name: emailAsTitle ? group.account.menuTitle : group.account.name,
                    email: includeEmails && !group.account.email.isEmpty ? group.account.email : nil,
                    inUse: group.inUse, vendors: group.rows.map(vendor))
        }
        unassigned = list.unassigned.map(vendor)
    }

    private static func level(_ remaining: Double) -> String {
        switch QuotaLevel(remainingPercent: remaining) {
        case .normal: return "normal"
        case .low: return "low"
        case .critical: return "critical"
        }
    }

    func json() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// The same list as text, one account after another as in the menu.
    func text(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var lines: [String] = []
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        func reset(_ date: Date?) -> String {
            guard let date else { return "" }
            formatter.dateFormat = Calendar.current.isDate(date, inSameDayAs: now) ? "HH:mm" : "d MMM HH:mm"
            return "  resets " + formatter.string(from: date)
        }
        func add(_ vendor: Vendor, indent: String) {
            let mark = vendor.state == "ready" ? (vendor.newSessions ? (vendor.lowestQuota ? "↓" : "→") : " ")
                : vendor.state == "signInRequired" ? "×" : vendor.state == "setup" ? " " : "?"
            var head = "\(indent)\(mark) \(vendor.name)"
            if vendor.newSessions && vendor.state != "ready" { head += "  (set for new sessions)" }
            if let count = vendor.oneTimeResets { head += "  one-time resets: \(count)" }
            lines.append(head)
            for limit in vendor.limits {
                let label = limit.label.padding(toLength: max(12, limit.label.count), withPad: " ", startingAt: 0)
                let percent = String(repeating: " ", count: max(0, 3 - String(limit.remainingPercent).count))
                    + "\(limit.remainingPercent)%"
                let level = limit.level == "normal" ? "" : "  \(limit.level)"
                lines.append("\(indent)    \(label) \(percent)\(reset(limit.resetsAt))\(level)")
            }
            if let note = vendor.note, !note.isEmpty { lines.append("\(indent)    \(note)") }
        }
        for account in accounts {
            let email = account.email.map { $0 == account.name ? "" : "  <\($0)>" } ?? ""
            lines.append("\(account.badge)  \(account.name)\(email)")
            account.vendors.forEach { add($0, indent: "  ") }
        }
        if !unassigned.isEmpty {
            lines.append("Unassigned")
            unassigned.forEach { add($0, indent: "  ") }
        }
        if accounts.isEmpty && unassigned.isEmpty { lines.append("No accounts configured in AI Fleet yet.") }
        lines.append("")
        lines.append("→ set for new sessions   ↓ set for new sessions, lowest quota   × sign in required   ? unavailable")
        if !live {
            formatter.dateFormat = "d MMM HH:mm"
            lines.append(asOf.map { "AI Fleet is not running: limits and logins are as of \(formatter.string(from: $0))." }
                ?? "AI Fleet has not saved its menu yet: open the app to see limits.")
        }
        return lines.joined(separator: "\n")
    }
}
