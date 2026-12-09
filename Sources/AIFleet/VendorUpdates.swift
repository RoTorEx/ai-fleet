import Foundation

/// A provider CLI package as its package manager names it. Fleet never installs a package
/// itself; it asks Homebrew or npm, which own the installation.
struct VendorPackage: Hashable {
    enum Manager: String { case formula, cask, npm }
    let manager: Manager
    let name: String

    static func formula(_ name: String) -> Self { Self(manager: .formula, name: name) }
    static func cask(_ name: String) -> Self { Self(manager: .cask, name: name) }
    static func npm(_ name: String) -> Self { Self(manager: .npm, name: name) }

    /// Homebrew keeps a formula's previous keg when cleanup is off, so running sessions keep
    /// their files. A cask upgrade purges the previous version and npm replaces the package
    /// directory, so a live session could lose helpers or modules it loads later.
    var keepsPreviousFiles: Bool { manager == .formula }
}

struct VendorUpdate: Identifiable, Equatable {
    let providerID: String
    let package: VendorPackage
    let installed: String
    let latest: String
    var id: String { "\(package.manager.rawValue):\(package.name)" }
    var providerName: String { ProviderCatalog.definition(for: providerID)?.name ?? providerID }
    var versions: String { "\(VendorUpdateCatalog.display(installed)) → \(VendorUpdateCatalog.display(latest))" }
}

enum VendorUpdateCatalog {
    /// Packages that install each provider's CLI. Every installed one is offered, so one
    /// update reaches every copy the package managers know about.
    static let packages: [String: [VendorPackage]] = [
        "codex": [.cask("codex"), .formula("codex"), .npm("@openai/codex")],
        "claude": [.cask("claude-code"), .cask("claude-code@latest"), .npm("@anthropic-ai/claude-code")],
        "kimi": [.formula("kimi-code"), .npm("@moonshot-ai/kimi-code")],
        "qwen": [.formula("qwen-code"), .npm("@qwen-code/qwen-code")],
        "antigravity": [.cask("antigravity-cli")],
        "grok": [.npm("@vibe-kit/grok-cli")],
    ]

    static func provider(for package: VendorPackage) -> String? {
        packages.first { $0.value.contains(package) }?.key
    }

    /// Casks append a build after a comma (`1.5.27,6126849739325440`); people read the version.
    static func display(_ version: String) -> String {
        String(version.split(separator: ",", maxSplits: 1).first ?? Substring(version))
    }

    /// Reads `brew outdated --json=v2 --greedy`. Pinned formulae stay where the user put them.
    static func brewUpdates(_ data: Data) -> [VendorUpdate] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var result: [VendorUpdate] = []
        for (key, manager) in [("formulae", VendorPackage.Manager.formula), ("casks", .cask)] {
            for entry in object[key] as? [[String: Any]] ?? [] {
                guard let name = entry["name"] as? String, entry["pinned"] as? Bool != true,
                      let latest = entry["current_version"] as? String,
                      let installed = (entry["installed_versions"] as? [String])?.last,
                      installed != latest else { continue }
                let package = VendorPackage(manager: manager, name: name)
                guard let provider = provider(for: package) else { continue }
                result.append(VendorUpdate(providerID: provider, package: package, installed: installed, latest: latest))
            }
        }
        return result
    }

    /// Reads `npm outdated -g --json`.
    static func npmUpdates(_ data: Data) -> [VendorUpdate] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return object.compactMap { name, value in
            guard let entry = value as? [String: Any], let installed = entry["current"] as? String,
                  let latest = entry["latest"] as? String, installed != latest else { return nil }
            let package = VendorPackage.npm(name)
            guard let provider = provider(for: package) else { return nil }
            return VendorUpdate(providerID: provider, package: package, installed: installed, latest: latest)
        }
    }

    static func sorted(_ updates: [VendorUpdate]) -> [VendorUpdate] {
        updates.sorted {
            let order = $0.providerName.localizedCaseInsensitiveCompare($1.providerName)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    static func upgradeArguments(_ update: VendorUpdate) -> [String] {
        switch update.package.manager {
        case .formula: return ["upgrade", "--formula", update.package.name]
        case .cask: return ["upgrade", "--cask", "--greedy", update.package.name]
        case .npm: return ["install", "--global", "\(update.package.name)@\(update.latest)"]
        }
    }

    /// Live sessions that could lose files if this package were replaced now. A cask session
    /// runs from the installed version's Caskroom directory; sessions left on an older, already
    /// removed version lose nothing more. An npm CLI runs inside a script runtime.
    static func blockingSessions(for update: VendorUpdate, processes: [CodexProcess],
                                 brewPrefix: String = VendorUpdateRunner.brewPrefix) -> Int {
        guard !update.package.keepsPreviousFiles else { return 0 }
        return processes.filter { process in
            guard process.providerID == update.providerID else { return false }
            switch update.package.manager {
            case .cask:
                return process.executable.hasPrefix("\(brewPrefix)/Caskroom/\(update.package.name)/\(update.installed)/")
            case .npm: return ["node", "bun"].contains(process.name)
            case .formula: return false
            }
        }.count
    }
}

/// Runs the package managers with the app's environment plus a predictable PATH.
enum VendorUpdateRunner {
    static var brew: URL? { ProviderInstallDetector.executableURL(named: ["brew"]) }
    static var npm: URL? { ProviderInstallDetector.executableURL(named: ["npm"]) }
    static var brewPrefix: String {
        brew?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().path ?? "/opt/homebrew"
    }

    static func environment(for tool: URL) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let directories = [tool.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin",
                           "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        environment["PATH"] = directories.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .joined(separator: ":")
        // Keep the previous formula keg for sessions that still use it.
        environment["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        environment["HOMEBREW_NO_ENV_HINTS"] = "1"
        environment["NO_COLOR"] = "1"
        return environment
    }

    static func available() -> [VendorUpdate] {
        var updates: [VendorUpdate] = []
        if let brew, let result = LocalCommandReader.readWithError(executableURL: brew,
            arguments: ["outdated", "--json=v2", "--greedy"], timeout: 180, environment: environment(for: brew)) {
            updates += VendorUpdateCatalog.brewUpdates(result.data)
        }
        // npm exits with 1 when something is outdated.
        if let npm, let result = LocalCommandReader.readWithError(executableURL: npm,
            arguments: ["outdated", "--global", "--json"], timeout: 120, environment: environment(for: npm)) {
            updates += VendorUpdateCatalog.npmUpdates(result.data)
        }
        return VendorUpdateCatalog.sorted(updates)
    }

    static let installTimeout: TimeInterval = 4 * 3600

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static func install(_ update: VendorUpdate) throws {
        let tool = update.package.manager == .npm ? npm : brew
        guard let tool else {
            throw Failure(errorDescription: "\(update.package.manager == .npm ? "npm" : "Homebrew") was not found.")
        }
        // A formula upgrade can also rebuild dependents such as rust with llvm. Stopping Homebrew
        // midway leaves libraries upgraded and their dependents unlinked, so allow hours, not minutes.
        guard let result = LocalCommandReader.readWithError(executableURL: tool,
            arguments: VendorUpdateCatalog.upgradeArguments(update), timeout: installTimeout, environment: environment(for: tool)) else {
            throw Failure(errorDescription: "\(update.providerName) update did not finish in time.")
        }
        guard result.exitCode == 0 else {
            let text = String(decoding: result.error, as: UTF8.self)
            let reason = text.split(separator: "\n").last { $0.contains("Error") } ?? text.split(separator: "\n").last
            throw Failure(errorDescription: "\(update.providerName) update failed\(reason.map { ": \($0)" } ?? ".")")
        }
    }
}

/// Finds new provider CLI versions and installs them without stopping live sessions.
@MainActor
final class VendorUpdateStore: ObservableObject {
    static let shared = VendorUpdateStore()

    @Published private(set) var updates: [VendorUpdate] = []
    @Published private(set) var installing: String?
    /// Updates waiting for the sessions that use the current files to end.
    @Published private(set) var queued: [String: Int] = [:]
    /// The last failure of each update stays visible until it succeeds or disappears.
    @Published private(set) var failures: [String: String] = [:]
    @Published private(set) var message: String?
    @Published private(set) var checking = false

    private var lastCheck: Date?
    private var checkTimer: Timer?
    private var queueTimer: Timer?
    private let checkInterval: TimeInterval = 3 * 3600

    func start() {
        guard checkTimer == nil else { return }
        check()
        checkTimer = Timer.scheduledTimer(withTimeInterval: checkInterval, repeats: true) { _ in
            Task { @MainActor in VendorUpdateStore.shared.check() }
        }
        checkTimer?.tolerance = 600
    }

    /// Manual Refresh also looks for updates, at most once every ten minutes.
    func checkIfStale() {
        guard let lastCheck, Date().timeIntervalSince(lastCheck) < 600 else { return check() }
    }

    func updates(for providerID: String) -> [VendorUpdate] { updates.filter { $0.providerID == providerID } }

    func visible(enabled: (String) -> Bool) -> [VendorUpdate] { updates.filter { enabled($0.providerID) } }

    func check() {
        // Homebrew holds one lock: a check never overlaps an install.
        guard !checking, installing == nil else { return }
        checking = true
        lastCheck = Date()
        Task {
            let found = await Task.detached(priority: .utility) { VendorUpdateRunner.available() }.value
            checking = false
            updates = found
            queued = queued.filter { id, _ in found.contains { $0.id == id } }
            failures = failures.filter { id, _ in found.contains { $0.id == id } }
            if queued.isEmpty { stopQueueTimer() } else { processQueue() }
        }
    }

    func install(_ updates: [VendorUpdate]) {
        for update in updates where installing != update.id {
            queued[update.id] = queued[update.id] ?? 0
            failures[update.id] = nil
        }
        message = nil
        processQueue()
    }

    private func processQueue() {
        guard installing == nil, !checking, !queued.isEmpty else { return }
        Task {
            let processes = await Task.detached(priority: .utility) { (try? CodexProcessControl.allInventory()) ?? [] }.value
            guard installing == nil, !checking else { return }
            var next: VendorUpdate?
            for (id, _) in queued {
                guard let update = updates.first(where: { $0.id == id }) else { queued[id] = nil; continue }
                let sessions = VendorUpdateCatalog.blockingSessions(for: update, processes: processes)
                queued[id] = sessions
                if sessions == 0 && next == nil { next = update }
            }
            guard let update = next else {
                if queued.isEmpty { stopQueueTimer() } else { startQueueTimer() }
                return
            }
            queued[update.id] = nil
            installing = update.id
            let result = await Task.detached(priority: .utility) { Result { try VendorUpdateRunner.install(update) } }.value
            installing = nil
            switch result {
            case .success:
                updates.removeAll { $0.id == update.id }
                failures[update.id] = nil
                message = "\(update.providerName) updated to \(VendorUpdateCatalog.display(update.latest))."
            case .failure(let error):
                failures[update.id] = error.localizedDescription
            }
            if queued.isEmpty {
                stopQueueTimer()
                check()
            } else {
                processQueue()
            }
        }
    }

    private func startQueueTimer() {
        guard queueTimer == nil else { return }
        queueTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in VendorUpdateStore.shared.processQueue() }
        }
        queueTimer?.tolerance = 5
    }

    private func stopQueueTimer() {
        queueTimer?.invalidate()
        queueTimer = nil
    }

    /// Menu title for one update, including why it is waiting.
    func title(for update: VendorUpdate) -> String {
        if installing == update.id { return "Updating \(update.providerName)…" }
        if failures[update.id] != nil { return "Retry \(update.providerName) \(update.versions) · failed" }
        if let sessions = queued[update.id] {
            return sessions > 0
                ? "\(update.providerName) \(update.versions) · after \(sessions) session\(sessions == 1 ? "" : "s") end"
                : "\(update.providerName) \(update.versions) · queued"
        }
        return "Update \(update.providerName) \(update.versions)"
    }

    func isPending(_ update: VendorUpdate) -> Bool { installing == update.id || queued[update.id] != nil }

    /// Sessions that still hold this provider's queued updates; nil when nothing waits.
    func waitingSessions(for providerID: String) -> Int? {
        let waiting = updates.filter { $0.providerID == providerID && queued[$0.id] != nil }
        return waiting.isEmpty ? nil : waiting.compactMap { queued[$0.id] }.max() ?? 0
    }

    /// Header line: progress, then failures, then the last success.
    var statusLine: (text: String, error: Bool)? {
        if let id = installing, let update = updates.first(where: { $0.id == id }) {
            return ("Updating \(update.providerName) \(update.versions)… Running sessions keep working.", false)
        }
        if !failures.isEmpty {
            return (failures.keys.sorted().compactMap { failures[$0] }.joined(separator: "\n"), true)
        }
        return message.map { ($0, false) }
    }
}
