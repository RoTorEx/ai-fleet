import AppKit
import Combine
import Foundation
import Darwin

struct AgentPane: Decodable, Equatable {
    let id: String
    let window: String
    /// The user named the window; otherwise its title only mirrors the active session.
    var window_named: Bool?
    let tab: String?
    let tab_index: Int
    let pane_index: Int
}

struct AgentSession: Decodable, Identifiable, Equatable {
    let id: String
    let provider: String
    let project: String
    let title: String
    let location: AgentPane?
    let linkReason: String?
    let state: String
    let activityState: String?
    let explanation: String
    let model: String?
    let reasoning: String?
    let request: String?
    let answer: String?
    /// The question or tool call the session waits on, without the latest-message fallback,
    /// and its provider ID: an alert tells a request without text yet, and the next request, by them.
    var waitingText: String? = nil
    var waitingID: String? = nil
    /// Whether the session's iTerm2 pane is currently focused in the frontmost iTerm2 window.
    var focused: Bool? = nil
    let updatedAt: Double?
    let activityObservedAt: Double?
    let dataVersion: Int?
    let pid: UInt32?
    let processStarted: UInt64?
    let cwd: String?
    let requestedAt: Double?
    let lastMessageAt: Double?
    let workingStartedAt: Double?
    let workStartedAt: Double?
    let workTimeSource: String?
    let stateSource: String?

    var needsYou: Bool { ["Approval", "Question", "Blocked"].contains(state) }
    var isWorking: Bool { state == "Working" }
    func activityIsStale(at now: Date) -> Bool {
        guard location != nil, let activityObservedAt, activityObservedAt.isFinite else { return false }
        return now.timeIntervalSince1970 - activityObservedAt > 15
    }

    var locationLabel: String {
        guard let pane = location else { return linkReason ?? "Unlinked" }
        return "\(pane.window) · tab \(pane.tab_index + 1) · pane \(pane.pane_index + 1)"
    }
}

enum AgentNotificationReason: String {
    case replyReady = "New reply"
    case approval = "Approval"
    case question = "Question"
    case blocked = "Blocked"
}

struct AgentNotificationTracker {
    static let defaultMinimumReplyTurnDuration: TimeInterval = 15

    private var previousStates: [String: String] = [:]
    private var previousWaiting: [String: String] = [:]
    private var lastSamples: [String: Date] = [:]
    private var workingObservedAt: [String: Date] = [:]
    private var hold = AgentAlertHold()
    private let startedAt: Date
    private let minimumReplyTurnDuration: TimeInterval

    init(startedAt: Date, minimumReplyTurnDuration: TimeInterval = 0) {
        self.startedAt = startedAt
        self.minimumReplyTurnDuration = minimumReplyTurnDuration
    }

    mutating func observe(_ sessions: [AgentSession], now: Date) -> [(AgentSession, AgentNotificationReason)] {
        let linked = sessions.filter { $0.location != nil }
        let linkedIDs = Set(linked.map(\.id))
        previousStates = previousStates.filter { linkedIDs.contains($0.key) }
        previousWaiting = previousWaiting.filter { linkedIDs.contains($0.key) }
        lastSamples = lastSamples.filter { linkedIDs.contains($0.key) }
        workingObservedAt = workingObservedAt.filter { linkedIDs.contains($0.key) }
        // The text hold must use the same pane clock as the transition detector.
        var fresh = Set<String>()
        let changes: [(AgentSession, AgentNotificationReason)] = linked.compactMap { session in
            guard let state = session.activityState, let seconds = session.activityObservedAt,
                  seconds.isFinite else { return nil }
            let sample = Date(timeIntervalSince1970: seconds)
            let last = lastSamples[session.id]
            guard sample >= startedAt, sample <= now, now.timeIntervalSince(sample) <= 15,
                  last.map({ sample > $0 }) ?? true else { return nil }
            if let last, sample.timeIntervalSince(last) > 15 {
                hold.discard(session.id)
                previousStates.removeValue(forKey: session.id)
                previousWaiting.removeValue(forKey: session.id)
                workingObservedAt.removeValue(forKey: session.id)
            }
            fresh.insert(session.id)
            lastSamples[session.id] = sample
            if state == "Unknown" {
                // Keep a known waiting state across unreadable samples, but break work continuity.
                if previousStates[session.id] == "Working" {
                    previousStates.removeValue(forKey: session.id)
                    workingObservedAt.removeValue(forKey: session.id)
                }
                return nil
            }
            if state == "Working" {
                let explicit = (session.workStartedAt ?? session.workingStartedAt).map(Date.init(timeIntervalSince1970:))
                if let explicit, explicit <= sample {
                    workingObservedAt[session.id] = explicit
                } else if workingObservedAt[session.id] == nil {
                    workingObservedAt[session.id] = sample
                }
            }
            // A second approval or question raised between samples keeps the state but changes the
            // request it waits on; it replaces the first alert. A first ID arriving is not new.
            let waiting = session.waitingID
            let earlierWaiting = waiting.flatMap { previousWaiting.updateValue($0, forKey: session.id) }
            if waiting == nil { previousWaiting.removeValue(forKey: session.id) }
            let previous = previousStates.updateValue(state, forKey: session.id)
            let workStart = (session.workStartedAt ?? session.workingStartedAt).map(Date.init(timeIntervalSince1970:))
                ?? workingObservedAt[session.id]
            if state != "Working" && state != "Approval" {
                workingObservedAt.removeValue(forKey: session.id)
            }
            guard let reason = AgentNotificationReason(rawValue: state), let previous else { return nil }
            if previous == state {
                guard [.approval, .question].contains(reason), let earlierWaiting, earlierWaiting != waiting else { return nil }
                return (session, reason)
            }
            if reason == .replyReady {
                guard previous == "Working" || previous == "Approval" else { return nil }
                if minimumReplyTurnDuration > 0, let workStart,
                   sample.timeIntervalSince(workStart) < minimumReplyTurnDuration {
                    return nil
                }
            }
            return (session, reason)
        }
        return hold.release(changes, in: linked, fresh: fresh, now: now)
    }
}

/// A waiting state is read from the pane, its text from the transcript, which Claude Code can
/// write a moment later. An approval or question with no text yet waits up to `limit` for it
/// instead of sounding as an empty banner. Only a fresh pane sample decides: a held alert fires
/// when its session still shows the request (with text, or at the limit), survives unreadable
/// samples, and is dropped once the session shows it moved on.
struct AgentAlertHold {
    static let limit: TimeInterval = 9
    private static let held: Set<AgentNotificationReason> = [.approval, .question]
    private static let movedOn: Set<String> = ["Working", "Opened", "New reply", "Approval", "Question", "Blocked", "Idle"]
    private var held: [String: (reason: AgentNotificationReason, since: Date)] = [:]

    mutating func release(_ fired: [(AgentSession, AgentNotificationReason)], in sessions: [AgentSession],
                          fresh: Set<String>, now: Date) -> [(AgentSession, AgentNotificationReason)] {
        var ready: [(AgentSession, AgentNotificationReason)] = []
        let firing = Set(fired.map(\.0.id))
        for (id, hold) in held where !firing.contains(id) {
            guard let live = sessions.first(where: { $0.id == id }) else { held.removeValue(forKey: id); continue }
            // A snapshot without a pane sample repeats old state and cannot release or drop anything.
            guard fresh.contains(id), let state = live.activityState else { continue }
            if state == hold.reason.rawValue {
                if Self.hasText(live, hold.reason) || now.timeIntervalSince(hold.since) >= Self.limit {
                    held.removeValue(forKey: id)
                    ready.append((live, hold.reason))
                }
            } else if Self.movedOn.contains(state) {
                held.removeValue(forKey: id)
            }
        }
        for (session, reason) in fired {
            held.removeValue(forKey: session.id)
            if Self.held.contains(reason) && !Self.hasText(session, reason) {
                held[session.id] = (reason, now)
            } else {
                ready.append((session, reason))
            }
        }
        return ready
    }

    mutating func discard(_ id: String) { held.removeValue(forKey: id) }

    /// The request's own text: a previous reply shown as the row's answer does not count.
    private static func hasText(_ session: AgentSession, _ reason: AgentNotificationReason) -> Bool {
        !(session.waitingText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum AgentFilter: String, CaseIterable {
    case all = "All", needsYou = "Needs you", working = "Working", idle = "Idle", unknown = "Unknown"

    func matches(_ session: AgentSession) -> Bool {
        switch self {
        case .all: return true
        case .needsYou: return session.needsYou
        case .working: return session.isWorking
        case .idle: return ["Idle", "Opened", "Untracked", "New reply"].contains(session.state)
        case .unknown: return !session.isWorking && !session.needsYou && !["Idle", "Opened", "Untracked", "New reply"].contains(session.state)
        }
    }
}

struct AgentGroup: Identifiable {
    let id: String
    let name: String
    let sessions: [AgentSession]

    static func make(_ sessions: [AgentSession]) -> [AgentGroup] {
        let groups = Dictionary(grouping: sessions, by: \.project)
        let names = Dictionary(grouping: groups.keys, by: { URL(fileURLWithPath: $0).lastPathComponent })
        return groups.keys.sorted().map { path in
            let url = URL(fileURLWithPath: path)
            let base = url.lastPathComponent
            let name = (names[base]?.count ?? 0) > 1 ? "\(url.deletingLastPathComponent().lastPathComponent)/\(base)" : base
            // Stable identities/order keep rows under the pointer during refreshes.
            return AgentGroup(id: path, name: name, sessions: groups[path]!.sorted { $0.id < $1.id })
        }
    }
}

struct AgentReply: Decodable {
    let `protocol`: Int
    let requestID: Int
    let kind: String
    let sessions: [AgentSession]?
    let observedAt: Double?
    let sessionID: String?
    let error: String?
    var warning: String? = nil
    var linking: Bool? = nil
    /// The jumped-to iTerm2 window number (its CGWindowID), sent with a successful jump.
    var windowID: UInt32? = nil
}

/// One bundled process, JSON lines over pipes; no shell and no external CLI lookup.
final class AgentTransport {
    private static let maximumResponseBytes = 8 * 1_048_576
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let queue = DispatchQueue(label: "dev.ai-fleet.agents.output", qos: .utility)
    private var buffer = Data()
    private var stopped = false

    init(executable: URL, receive: @escaping (Data) -> Void, exited: @escaping () -> Void) throws {
        process.executableURL = executable
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.terminationHandler = { _ in exited() }
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            guard let self else { return }
            let withinLimit = self.queue.sync {
                let previousCount = self.buffer.count
                self.buffer.append(chunk)
                var start = self.buffer.startIndex
                var search = self.buffer.index(start, offsetBy: previousCount)
                while let end = self.buffer[search...].firstIndex(of: 10) {
                    guard end - start <= Self.maximumResponseBytes else { return false }
                    receive(Data(self.buffer[start..<end]))
                    start = end + 1
                    search = start
                }
                self.buffer.removeSubrange(..<start)
                return self.buffer.count <= Self.maximumResponseBytes
            }
            if !withinLimit {
                handle.readabilityHandler = nil
                if self.process.isRunning { self.process.terminate() }
            }
        }
        do { try process.run() } catch {
            output.fileHandleForReading.readabilityHandler = nil
            throw error
        }
    }

    func send(_ request: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: request)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        // EOF lets the engine drop/reap its helpers, including in-flight work.
        try? input.fileHandleForWriting.close()
        let worker = process
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4) {
            if worker.isRunning { worker.terminate() }
        }
    }

    deinit { stop() }
}

@MainActor
final class AgentSessionsService: ObservableObject {
    @Published private(set) var sessions: [AgentSession] = []
    @Published private(set) var error: String?
    @Published private(set) var warning: String?
    @Published private(set) var jumpError: String?
    @Published private(set) var observedAt: Date?
    @Published private(set) var isLoading = false
    @Published private(set) var isLinking = false
    @Published private(set) var jumpingID: String?
    @Published private(set) var selectedID: String?
    /// Lives here rather than in the view: menu content is rebuilt on every open.
    @Published var collapsedGroups = Set<String>()
    @Published var filter: AgentFilter = .all
    /// Alerts still on screen or in Notification Center, newest first, one per session, kept to
    /// withdraw each once it is over. Memory only: session text is never persisted by Fleet.
    private(set) var alerts: [AgentAlert] = []
    /// Session IDs whose alert is over, so its delivered macOS notification can be withdrawn.
    var onAlertsRetired: (([String]) -> Void)?
    /// Called on the first valid snapshot after startup/reconnect so orphaned banners from an earlier run are pruned.
    var onOrphanPrune: ((Set<String>) -> Void)?
    /// Whether `✅ Reply ready` alerts are delivered (Approval / Question / Blocked always deliver when enabled).
    var notifyOnReplyReady = true
    /// Seconds before any unopened agent alert (`✅`, `💬`, `✋`, `⛔`) is automatically withdrawn (0 = never).
    var alertTTL: TimeInterval = 10 * 60
    /// Minimum work duration (seconds) before a finished turn sends a `✅ Reply ready` banner.
    var minimumReplyTurnDuration: TimeInterval = AgentNotificationTracker.defaultMinimumReplyTurnDuration
    private var prunedOrphansForConnection = false
    private var transport: AgentTransport?
    private var transportDraining = false
    private var timer: Timer?
    private var pollingInterval: TimeInterval = 2
    private var generation = UUID()
    private var nextID = 0
    private var pendingRefresh: Int?
    private var pendingJump: Int?
    private var refreshStarted: ContinuousClock.Instant?
    private var jumpStarted: Date?
    private(set) var isVisible = false
    private let executableURL: URL?
    private var notificationHandler: ((AgentAlert) -> Void)?
    private var notificationTracker: AgentNotificationTracker?
    private var notificationJump: (sessionID: String, completion: (_ error: String?, _ windowID: UInt32?) -> Void)?
    private var isObserving: Bool { isVisible || notificationHandler != nil || notificationJump != nil }

    init(executableURL: URL? = nil) {
        self.executableURL = executableURL
    }

    var contracts: [AgentSessionContract] {
        let now = Date()
        return sessions.map {
            AgentSessionContract(session: $0, observedAt: observedAt, stale: isStale || !isObserving || $0.activityIsStale(at: now))
        }
    }

    var groups: [AgentGroup] { AgentGroup.make(sessions) }
    var isStale: Bool { error != nil || (observedAt.map { Date().timeIntervalSince($0) > 15 } ?? false) }

    func start() {
        guard !isVisible else { return }
        isVisible = true
        startObservation()
    }

    func setNotificationsEnabled(
        _ enabled: Bool,
        deliver: @escaping (AgentAlert) -> Void = { _ in }
    ) {
        notificationHandler = enabled ? deliver : nil
        if !enabled { alerts.removeAll() }
        resetNotificationTracking()
        if enabled { startObservation() }
        else if !isObserving { stopObservation() }
    }

    private func resetNotificationTracking() {
        notificationTracker = notificationHandler == nil ? nil : AgentNotificationTracker(
            startedAt: Date(),
            minimumReplyTurnDuration: minimumReplyTurnDuration
        )
        prunedOrphansForConnection = false
    }

    private func startObservation() {
        if timer != nil {
            if notificationJump != nil { refresh(force: true) }
            return
        }
        refresh(force: true)
        guard isObserving else { return }
        schedulePolls()
    }

    func setPollingInterval(_ interval: TimeInterval) {
        guard interval != pollingInterval else { return }
        pollingInterval = interval
        if isObserving { schedulePolls() }
    }

    private func schedulePolls() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: pollingInterval, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard self?.timer === timer else { return }
                self?.refresh()
            }
        }
        timer?.tolerance = 0.3
    }

    func stop() {
        isVisible = false
        if !isObserving { stopObservation() }
    }

    private func stopObservation() {
        timer?.invalidate()
        timer = nil
        drainTransport()
        pendingJump = nil
        isLoading = false
        isLinking = false
        jumpingID = nil
    }

    private func drainTransport() {
        guard let transport, !transportDraining else { return }
        transportDraining = true
        pendingRefresh = nil
        refreshStarted = nil
        transport.stop()
    }

    /// The engine lives in `Contents/Helpers`. From `Contents/MacOS` macOS would take it for a
    /// second running AI Fleet, and an Apple event meant for the app could land there unanswered.
    nonisolated static func bundledEngine(in bundle: URL) -> URL? {
        let engine = bundle.appendingPathComponent("Contents/Helpers/fleet-session-engine")
        return FileManager.default.isExecutableFile(atPath: engine.path) ? engine : nil
    }

    private func connect() throws {
        guard transport == nil else { return }
        guard let executable = executableURL ?? Self.bundledEngine(in: Bundle.main.bundleURL) else {
            throw NSError(domain: "Agents", code: 1, userInfo: [NSLocalizedDescriptionKey: "Session engine is missing. Reinstall AI Fleet."])
        }
        generation = UUID()
        let token = generation
        transport = try AgentTransport(executable: executable, receive: { [weak self] data in
            Task { @MainActor in
                guard let self, self.generation == token, !self.transportDraining else { return }
                self.receive(data)
            }
        }, exited: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                let expectedExit = self.transportDraining
                self.transport = nil
                self.transportDraining = false
                self.pendingRefresh = nil
                self.isLoading = false
                self.isLinking = false
                guard self.isObserving else { return }
                if expectedExit {
                    self.refresh(force: true)
                    return
                }
                self.error = "Session engine stopped. Refresh to reconnect."
                self.resetNotificationTracking()
                if self.pendingJump != nil || self.notificationJump != nil {
                    self.finishJump(error: self.error)
                }
            }
        })
    }

    func refresh(force: Bool = false) {
        guard isObserving, !transportDraining else { return }
        if let started = jumpStarted, pendingJump != nil, Date().timeIntervalSince(started) > 8 {
            finishJump(error: "Terminal did not confirm the jump. Retry.")
            guard isObserving else { return }
        }
        if pendingRefresh != nil {
            if let started = refreshStarted, started.duration(to: .now) > .seconds(15) {
                error = "Session scan is taking longer than expected. Last results are stale."
                isLoading = false
                isLinking = false
                drainTransport()
                resetNotificationTracking()
                if notificationJump != nil || pendingJump != nil { finishJump(error: error) }
            }
            return
        }
        do {
            try connect()
            nextID += 1
            pendingRefresh = nextID
            refreshStarted = .now
            isLoading = sessions.isEmpty
            try transport?.send(["requestId": nextID, "command": "refresh", "force": force, "progressive": true])
        } catch {
            self.error = error.localizedDescription
            resetNotificationTracking()
            drainTransport()
            pendingRefresh = nil
            isLoading = false
            isLinking = false
            if notificationJump != nil, pendingJump == nil { finishJump(error: self.error) }
        }
    }

    func jump(to session: AgentSession) {
        guard session.location != nil, pendingJump == nil, notificationJump == nil, isVisible, !transportDraining else { return }
        sendJump(to: session.id)
    }

    func jumpFromNotification(_ sessionID: String, completion: @escaping (_ error: String?, _ windowID: UInt32?) -> Void) {
        guard pendingJump == nil, notificationJump == nil else { return }
        notificationJump = (sessionID, completion)
        jumpError = nil
        if transport != nil, !transportDraining, !isStale, sessions.contains(where: { $0.id == sessionID && $0.location != nil }) {
            sendJump(to: sessionID, background: true)
        } else {
            startObservation()
        }
    }

    /// `background`: a notification click fronts the window itself (WindowReveal), so the pane
    /// only has to be selected in its own window. A panel click needs it in iTerm's front window.
    private func sendJump(to sessionID: String, background: Bool = false) {
        selectedID = sessionID
        jumpError = nil
        do {
            try connect()
            nextID += 1
            pendingJump = nextID
            jumpingID = sessionID
            jumpStarted = Date()
            try transport?.send(["requestId": nextID, "command": "jump", "sessionId": sessionID, "background": background])
        } catch {
            finishJump(error: error.localizedDescription)
        }
    }

    /// The engine selected the pane but its window could not be brought forward.
    func reportRevealFailure() {
        jumpError = "The session's window could not be brought forward. Open it from iTerm2."
    }

    private func finishJump(error: String?, windowID: UInt32? = nil) {
        pendingJump = nil
        jumpingID = nil
        jumpError = error
        let completion = notificationJump?.completion
        notificationJump = nil
        if !isObserving { stopObservation() }
        completion?(error, error == nil ? windowID : nil)
    }

    func receive(_ data: Data) {
        guard let reply = try? JSONDecoder().decode(AgentReply.self, from: data), reply.protocol == 1 else {
            error = "Session engine returned an unsupported response. Reinstall AI Fleet."
            resetNotificationTracking()
            pendingRefresh = nil
            isLoading = false
            isLinking = false
            if notificationJump != nil { finishJump(error: error) }
            return
        }
        if reply.kind == "inventory", reply.requestID == pendingRefresh, let sessions = reply.sessions {
            isLoading = false
            updateInventory(sessions, from: reply)
            return
        }
        if reply.kind == "snapshot", reply.requestID == pendingRefresh {
            pendingRefresh = nil
            isLoading = false
            let late = refreshStarted.map { $0.duration(to: .now) > .seconds(15) } ?? false
            refreshStarted = nil
            timer?.fireDate = Date().addingTimeInterval(pollingInterval)
            if late { resetNotificationTracking() }
            error = reply.error
            if let sessions = reply.sessions, reply.error == nil {
                updateInventory(sessions, from: reply)
                let now = Date()
                if !prunedOrphansForConnection {
                    prunedOrphansForConnection = true
                    let activeAlertSessionIDs = Set(alerts.map(\.session.id))
                    onOrphanPrune?(activeAlertSessionIDs)
                }
                let fired = late ? [] : (notificationTracker?.observe(sessions, now: now) ?? [])
                    .filter { notifyOnReplyReady || $0.1 != .replyReady }
                // Alerts fired by this snapshot are judged from the next one, so a reply that lands in
                // the pane being watched still sounds before it leaves.
                let firing = Set(fired.map(\.0.id))
                let over = alerts.filter { !$0.isCurrent(in: sessions) || $0.isExpired(at: now, ttl: alertTTL) }.map(\.session.id)
                if !over.isEmpty || !firing.isEmpty {
                    alerts.removeAll { over.contains($0.session.id) || firing.contains($0.session.id) }
                }
                // A session firing again reuses its notification; withdrawing it here could race the new one.
                let retired = over.filter { !firing.contains($0) }
                if !retired.isEmpty { onAlertsRetired?(retired) }
                for (session, reason) in fired {
                    let alert = AgentAlert(id: UUID().uuidString, session: session, reason: reason, date: now)
                    alerts.insert(alert, at: 0)
                    notificationHandler?(alert)
                }
            } else {
                isLinking = false
                resetNotificationTracking()
            }
            if let target = notificationJump?.sessionID, pendingJump == nil {
                if late || reply.error != nil {
                    finishJump(error: reply.error ?? "Session scan took too long. Try opening the notification again.")
                } else if reply.sessions?.contains(where: { $0.id == target && $0.location != nil }) == true {
                    sendJump(to: target, background: true)
                } else if reply.linking != true || reply.sessions?.contains(where: { $0.id == target }) != true {
                    finishJump(error: "This session has ended or its iTerm2 pane could not be found.")
                }
            }
        } else if reply.kind == "jump", reply.requestID == pendingJump {
            finishJump(error: reply.error, windowID: reply.windowID)
        }
    }

    private func updateInventory(_ sessions: [AgentSession], from reply: AgentReply) {
        if self.sessions != sessions { self.sessions = sessions }
        let time = reply.observedAt.map(Date.init(timeIntervalSince1970:))
        if observedAt != time { observedAt = time }
        if isLinking != (reply.linking == true) { isLinking = reply.linking == true }
        if (reply.kind == "snapshot" || reply.warning != nil), warning != reply.warning {
            warning = reply.warning
        }
    }
}
