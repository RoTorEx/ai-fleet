import AppKit
import SwiftUI
import UserNotifications
import XCTest
@testable import AIFleet

final class AgentSessionsTests: XCTestCase {
    private static let rows = #"""
    [
      {"id":"7-10","provider":"codex","project":"/work/client/project","title":"Review authentication","dataVersion":1,"pid":7,"processStarted":10,"lastMessageAt":1799999990,"workStartedAt":1799999980,"workTimeSource":"observed","stateSource":"terminalHeuristic","state":"Working","explanation":"Working","location":{"id":"pane-7","window":"Client","tab_index":1,"pane_index":0}},
      {"id":"8-10","provider":"claude","project":"/personal/project","title":"Check deployment","state":"Approval","explanation":"Needs approval","location":null,"linkReason":"Ambiguous pane linkage"}
    ]
    """#

    func testGroupingPreservesDuplicateProjectNamesAndIndependentSessionIdentities() throws {
        let sessions = try JSONDecoder().decode([AgentSession].self, from: Data(Self.rows.utf8))
        let groups = AgentGroup.make(sessions)
        XCTAssertEqual(Set(groups.map(\.name)), Set(["client/project", "personal/project"]))
        XCTAssertEqual(sessions[0].locationLabel, "Client · tab 2 · pane 1")
        XCTAssertTrue(sessions[0].isWorking)
        XCTAssertTrue(sessions[1].needsYou)
        XCTAssertNil(sessions[1].location)
    }

    func testFiltersSplitWorkingWaitingAndIdleSessions() throws {
        let sessions = try JSONDecoder().decode([AgentSession].self, from: Data(Self.rows.utf8))
        XCTAssertEqual(sessions.filter(AgentFilter.working.matches).map(\.id), ["7-10"])
        XCTAssertEqual(sessions.filter(AgentFilter.needsYou.matches).map(\.id), ["8-10"])
        XCTAssertTrue(sessions.filter(AgentFilter.idle.matches).isEmpty)
        XCTAssertEqual(sessions.filter(AgentFilter.all.matches).count, 2)
    }

    func testUnknownProviderActivityIsVisibleWithoutBeingLabelledIdle() throws {
        let rows = #"[{"id":"kimi-1","provider":"kimi","project":"/work","title":"Kimi","state":"Unknown","explanation":"No verified state markers","location":null}]"#
        let sessions = try JSONDecoder().decode([AgentSession].self, from: Data(rows.utf8))
        XCTAssertEqual(sessions.filter(AgentFilter.all.matches).count, 1)
        XCTAssertEqual(sessions.filter(AgentFilter.unknown.matches).count, 1)
        XCTAssertTrue(sessions.filter(AgentFilter.idle.matches).isEmpty)
        XCTAssertTrue(sessions.filter(AgentFilter.working.matches).isEmpty)
    }

    private func sample(_ state: String, at time: Double, text: String? = nil,
                        project: String = "/work/demo", linked: Bool = true) throws -> AgentSession {
        var row: [String: Any] = [
            "id": "7-10", "provider": "codex", "project": project, "title": "Review",
            "state": state, "explanation": "", "activityState": state, "activityObservedAt": time
        ]
        if linked { row["location"] = ["id": "pane", "window": "Work", "tab_index": 0, "pane_index": 0] }
        row["waitingText"] = text
        return try JSONDecoder().decode(AgentSession.self, from: JSONSerialization.data(withJSONObject: row))
    }

    func testHeldHelpRequiresFreshEvidenceFromTheSamePane() throws {
        for interruption in ["gap", "unlink", "answered", "still waiting"] {
            var tracker = AgentNotificationTracker(startedAt: Date(timeIntervalSince1970: 100))
            func observe(_ session: AgentSession, now: Double) -> [AgentNotificationReason] {
                tracker.observe([session], now: Date(timeIntervalSince1970: now)).map(\.1)
            }
            XCTAssertEqual(observe(try sample("Working", at: 101), now: 101), [])
            XCTAssertEqual(observe(try sample("Question", at: 102), now: 102), [])
            XCTAssertEqual(observe(try sample("Question", at: 102, text: "Cached"), now: 112), [])
            XCTAssertEqual(observe(try sample("Question", at: 103, text: "Late"), now: 119), [])
            switch interruption {
            case "gap":
                XCTAssertEqual(observe(try sample("Question", at: 120, text: "Old"), now: 120), [])
            case "unlink":
                XCTAssertEqual(observe(try sample("Question", at: 115, linked: false), now: 119), [])
                XCTAssertEqual(observe(try sample("Question", at: 116, text: "Old"), now: 120), [])
            case "answered":
                XCTAssertEqual(observe(try sample("Working", at: 115), now: 119), [])
            default:
                XCTAssertEqual(observe(try sample("Question", at: 115, text: "Choose"), now: 119), [.question])
                XCTAssertEqual(observe(try sample("Question", at: 116, text: "Choose"), now: 120), [])
            }
        }
    }

    @MainActor
    func testNativeAlertsKeepSessionIdentityAcrossRenameAndStayQuietAfterRestart() throws {
        var tracker = AgentNotificationTracker(startedAt: Date(timeIntervalSince1970: 100))
        var banners: [(String, String, NotificationSoundEvent)] = []
        func deliver(_ state: String, _ time: Double, project: String = "/work/renamed") throws {
            let row = try sample(state, at: time, text: "Choose", project: project)
            let now = Date(timeIntervalSince1970: time)
            for (session, reason) in tracker.observe([row], now: now) {
                let alert = AgentAlert(id: "fixture", session: session, reason: reason, date: now)
                banners.append((NotificationService.agentIdentifier(session.id), alert.text(showText: false).title,
                                NotificationSoundEvent(reason: reason)))
            }
        }
        try deliver("Working", 101, project: "/work/original")
        try deliver("Working", 111)
        try deliver("New reply", 121)
        try deliver("New reply", 121)
        try deliver("New reply", 122)
        try deliver("Question", 123)
        try deliver("Question", 124)
        tracker = AgentNotificationTracker(startedAt: Date(timeIntervalSince1970: 125))
        try deliver("Question", 124)
        try deliver("Question", 126)
        try deliver("Working", 127)
        try deliver("Approval", 128)
        try deliver("Blocked", 129)
        XCTAssertEqual(banners.map(\.2), [.done, .needsYou, .needsYou, .needsYou])
        XCTAssertTrue(banners.allSatisfy { $0.0 == "aifleet-agent-7-10" && $0.1.contains("renamed") })
    }

    func testSessionAlertsUseFreshActivityAndRearmAfterKnownChanges() throws {
        let start = Date(timeIntervalSince1970: 100)
        var tracker = AgentNotificationTracker(startedAt: start)
        func sample(_ activity: String?, at seconds: Double, id: String = "7-10") throws -> [AgentNotificationReason] {
            var row: [String: Any] = [
                "id": id, "provider": "codex", "project": "/work/project", "title": "Codex",
                "state": "Opened", "explanation": "Idle", "activityObservedAt": seconds,
                "location": ["id": "pane", "window": "Client", "tab_index": 0, "pane_index": 0]
            ]
            row["activityState"] = activity
            row["waitingText"] = "Example request"
            let data = try JSONSerialization.data(withJSONObject: row)
            let session = try JSONDecoder().decode(AgentSession.self, from: data)
            return tracker.observe([session], now: Date(timeIntervalSince1970: seconds + 1)).map { $0.1 }
        }

        XCTAssertEqual(try sample("Working", at: 99), [])
        XCTAssertEqual(try sample("Working", at: 101), [])
        XCTAssertEqual(try sample(nil, at: 101), [])
        XCTAssertEqual(try sample("New reply", at: 106), [.replyReady])
        XCTAssertEqual(try sample("Approval", at: 111), [.approval])
        XCTAssertEqual(try sample("Unknown", at: 116), [])
        XCTAssertEqual(try sample("Approval", at: 121), [])
        XCTAssertEqual(try sample("Working", at: 126), [])
        XCTAssertEqual(try sample("Blocked", at: 131), [.blocked])
        XCTAssertEqual(try sample("Question", at: 151), [])
        XCTAssertEqual(try sample("Working", at: 156), [])
        XCTAssertEqual(try sample("Unknown", at: 161), [])
        XCTAssertEqual(try sample("New reply", at: 166), [])
        XCTAssertEqual(try sample("Approval", at: 171, id: "7-11"), [])
        XCTAssertEqual(try sample("Question", at: 176, id: "7-11"), [.question])
        XCTAssertEqual(try sample("Approval", at: 181, id: "7-11"), [.approval])
        XCTAssertEqual(try sample("New reply", at: 186, id: "7-11"), [.replyReady])
    }

    func testStaggeredPaneReadsKeepIndependentAlertBaselines() throws {
        var tracker = AgentNotificationTracker(startedAt: Date(timeIntervalSince1970: 100))
        func row(_ id: String, _ state: String?, _ time: Double) throws -> AgentSession {
            var fields: [String: Any] = [
                "id": id, "provider": "codex", "project": "/work/project", "title": "Codex",
                "state": state ?? "Working", "explanation": "", "activityObservedAt": time,
                "location": ["id": id, "window": "Work", "tab_index": 0, "pane_index": 0]
            ]
            fields["activityState"] = state
            return try JSONDecoder().decode(AgentSession.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        func sample(_ time: Double, first: AgentSession, second: AgentSession) -> [String] {
            tracker.observe([first, second], now: Date(timeIntervalSince1970: time)).map { $0.0.id }
        }

        XCTAssertEqual(try sample(102, first: row("first", "Working", 101), second: row("second", nil, 101)), [])
        XCTAssertEqual(try sample(111, first: row("first", nil, 101), second: row("second", "Working", 110)), [])
        XCTAssertEqual(try sample(120, first: row("first", "New reply", 118), second: row("second", "New reply", 119)), ["second"])
        XCTAssertEqual(try sample(121, first: row("first", "New reply", 118), second: row("second", "New reply", 119)), [])
    }

    private func alert(_ reason: AgentNotificationReason, title: String = "⠂ Fix sign-in (codex)", tab: String? = "Authentication",
                       pane: Int = 0, text: String = "", namedWindow: Bool = false,
                       project: String = "/work/Thira", provider: String = "codex") throws -> AgentAlert {
        let tabField = tab.map { #""tab":"\#($0)","# } ?? ""
        let row = #"{"id":"7-10","provider":"\#(provider)","project":"\#(project)","title":"\#(title)","state":"Opened","explanation":"",\#(text)"location":{"id":"pane","window":"Work","window_named":\#(namedWindow),\#(tabField)"tab_index":2,"pane_index":\#(pane)}}"#
        let session = try JSONDecoder().decode(AgentSession.self, from: Data(row.utf8))
        return AgentAlert(id: "a", session: session, reason: reason, date: Date())
    }

    func testKimiReplyUsesTheSharedDialogueAndMessageVisibilitySetting() throws {
        let done = try alert(.replyReady, title: "Review (kimi)", text: #""request":"Review the report","answer":"The report is ready.","#,
                             namedWindow: true, provider: "kimi")
        XCTAssertEqual(done.text(showText: true), FleetNotificationText(title: "✅ Kimi · Thira", subtitle: "Review",
            body: "👤: Review the report\n\n🤖: The report is ready.\n\nWork — tab 3"))
        XCTAssertEqual(done.text(showText: false).body, "Work — tab 3")
    }

    func testAlertLeadsWithGlyphAndProviderThenNamesTheSessionAndEndsWithThePlace() throws {
        let text = try alert(.replyReady).text(showText: false)
        XCTAssertEqual(text.title, "✅ Codex · Thira", "The glyph is the type; no type word")
        XCTAssertEqual(text.subtitle, "Fix sign-in")
        XCTAssertEqual(text.body, "tab 3", "An unnamed window only mirrors its active session, so it is not shown")
        XCTAssertEqual(try alert(.question, pane: 1, namedWindow: true).text(showText: false).body, "Work — tab 3 · pane 2")
        XCTAssertEqual(try alert(.approval, project: NSHomeDirectory()).text(showText: false).title, "✋ Codex",
                       "The home folder is no project")
    }

    func testAlertNameFallsBackToTheTabTitleAndIsOmittedWhenItSaysNoMoreThanTheProject() throws {
        XCTAssertEqual(try alert(.approval, title: "(codex)", tab: "Investigate sign-in").text(showText: false).subtitle,
                       "Investigate sign-in")
        XCTAssertEqual(try alert(.approval, title: "(codex)", tab: nil).text(showText: false).subtitle, "")
        XCTAssertEqual(try alert(.question, title: "agy (antigravity)", tab: nil).text(showText: false).subtitle, "",
                       "Antigravity CLI names an untitled pane after its command")
        XCTAssertEqual(try alert(.approval, title: "Thira", tab: nil).text(showText: false).subtitle, "",
                       "The project already stands in the title")
    }

    func testAlertNameDropsCodexStatusPrefixAndProjectFolderSuffix() throws {
        XCTAssertEqual(try alert(.approval, title: "[ ! ] Action Required | Check BMW documents | Thira (codex)").name,
                       "Check BMW documents")
        XCTAssertEqual(try alert(.replyReady, title: "Check BMW documents | Thira").name, "Check BMW documents")
        XCTAssertEqual(try alert(.replyReady, title: "Compare A | B").name, "Compare A | B", "Only the project folder is dropped")
        XCTAssertEqual(try alert(.replyReady, title: "[draft] notes").name, "[draft] notes")
    }

    func testMessageTextIsADialogueInParagraphsThatFitsTheOpenBanner() throws {
        let request = Array(repeating: "refactor", count: 20).joined(separator: " ")
        let reply = "## Result\\n**Done** with `make check`. " + Array(repeating: "detail", count: 60).joined(separator: " ")
        let fields = #""request":"\#(request)","answer":"\#(reply)","#
        let done = try alert(.replyReady, text: fields).text(showText: true).body.components(separatedBy: "\n\n")
        XCTAssertEqual(done.count, 3, "Request, reply and place are separate paragraphs")
        XCTAssertTrue(done[0].hasPrefix("👤: refactor refactor") && done[0].hasSuffix("…"))
        XCTAssertLessThanOrEqual(done[0].count, AgentAlert.lineWidth, "A little of the request: one line")
        XCTAssertTrue(done[1].hasPrefix("🤖: Result Done with make check. detail"), done[1])
        XCTAssertLessThanOrEqual(done[1].count, AgentAlert.dialogueReplyLimit + 5)
        XCTAssertEqual(done[2], "tab 3")

        for reason in [AgentNotificationReason.question, .blocked, .approval] {
            let alone = try alert(reason, text: fields).text(showText: true).body.components(separatedBy: "\n\n")
            XCTAssertEqual(alone.count, 2, "A question, blocker or approval is the agent speaking alone")
            XCTAssertTrue(alone[0].hasPrefix("🤖: Result Done"))
            XCTAssertGreaterThan(alone[0].count, done[1].count, "Without the request the reply gets its lines")
        }
        // Ten open lines: one request line, the reply, the place and two blank lines.
        XCTAssertLessThanOrEqual(AgentAlert.dialogueReplyLimit + 5, 6 * AgentAlert.lineWidth)
        XCTAssertLessThanOrEqual(AgentAlert.replyLimit + 5, 8 * AgentAlert.lineWidth)
        XCTAssertEqual(try alert(.replyReady, text: fields).text(showText: false).body, "tab 3", "The switch keeps session text out")
        XCTAssertEqual(try alert(.approval).text(showText: true).body, "tab 3", "No bound transcript leaves only the place")
    }

    func testEmptyApprovalWaitsBrieflyForItsTextInsteadOfSoundingBlank() throws {
        func session(_ state: String, answer: String? = nil, sampled: Bool = true) throws -> AgentSession {
            let answerField = answer.map { #","answer":"\#($0)","waitingText":"\#($0)""# } ?? ""
            let activity = sampled ? #","activityState":"\#(state)""# : ""
            let row = #"{"id":"7-10","provider":"claude","project":"/work","title":"Claude","state":"\#(state)","explanation":"","location":null\#(answerField)\#(activity)}"#
            return try JSONDecoder().decode(AgentSession.self, from: Data(row.utf8))
        }
        let start = Date(timeIntervalSince1970: 1000)
        var hold = AgentAlertHold()
        let blank = try session("Approval")
        XCTAssertTrue(hold.release([(blank, .approval)], in: [blank], fresh: ["7-10"], now: start).isEmpty, "No text yet: wait")
        let filled = try session("Approval", answer: "Bash: git push")
        let ready = hold.release([], in: [filled], fresh: ["7-10"], now: start.addingTimeInterval(5))
        XCTAssertEqual(ready.map(\.0.answer), ["Bash: git push"], "Fires with the text as soon as it arrives")
        XCTAssertTrue(hold.release([], in: [filled], fresh: ["7-10"], now: start.addingTimeInterval(6)).isEmpty, "Only once")

        XCTAssertTrue(hold.release([(blank, .approval)], in: [blank], fresh: ["7-10"], now: start).isEmpty)
        XCTAssertEqual(hold.release([], in: [blank], fresh: ["7-10"], now: start.addingTimeInterval(AgentAlertHold.limit)).count, 1,
                       "Still blank after the limit: fire anyway rather than miss the request")

        XCTAssertTrue(hold.release([(blank, .approval)], in: [blank], fresh: ["7-10"], now: start).isEmpty)
        let moved = try session("Working")
        XCTAssertTrue(hold.release([], in: [moved], fresh: ["7-10"], now: start.addingTimeInterval(10)).isEmpty, "Answered meanwhile: no banner")
        XCTAssertTrue(hold.release([], in: [blank], fresh: ["7-10"], now: start.addingTimeInterval(11)).isEmpty, "And it stays dropped")

        // Unreadable samples prove nothing; the request then returns with its text.
        XCTAssertTrue(hold.release([(blank, .approval)], in: [blank], fresh: ["7-10"], now: start).isEmpty)
        XCTAssertTrue(hold.release([], in: [try session("Unknown")], fresh: ["7-10"], now: start.addingTimeInterval(4)).isEmpty)
        XCTAssertEqual(hold.release([], in: [filled], fresh: ["7-10"], now: start.addingTimeInterval(8)).count, 1, "Unknown kept the hold")

        // A cached snapshot past the limit waits for a fresh sample before firing.
        XCTAssertTrue(hold.release([(blank, .approval)], in: [blank], fresh: ["7-10"], now: start).isEmpty)
        let cached = try session("Approval", sampled: false)
        XCTAssertTrue(hold.release([], in: [cached], fresh: [], now: start.addingTimeInterval(20)).isEmpty)
        XCTAssertTrue(hold.release([], in: [moved], fresh: ["7-10"], now: start.addingTimeInterval(21)).isEmpty, "The fresh sample shows it was answered")

        // The row's answer can be the previous reply; only the request's own text releases early.
        let previousReply = try JSONDecoder().decode(AgentSession.self, from: Data(#"{"id":"7-10","provider":"claude","project":"/work","title":"Claude","state":"Approval","activityState":"Approval","explanation":"","location":null,"answer":"Tests pass."}"#.utf8))
        XCTAssertTrue(hold.release([(previousReply, .approval)], in: [previousReply], fresh: ["7-10"], now: start).isEmpty)
        XCTAssertEqual(hold.release([], in: [filled], fresh: ["7-10"], now: start.addingTimeInterval(5)).map(\.0.answer), ["Bash: git push"])

        let done = try session("New reply")
        XCTAssertEqual(hold.release([(done, .replyReady)], in: [done], fresh: ["7-10"], now: start).count, 1, "A finished reply never waits")
        let blocked = try session("Blocked")
        XCTAssertEqual(hold.release([(blocked, .blocked)], in: [blocked], fresh: ["7-10"], now: start).count, 1, "Nor does a blocker")
    }

    func testASecondApprovalBetweenSamplesReplacesTheFirst() throws {
        func sample(_ state: String, id: String?, at seconds: Double) throws -> [AgentSession] {
            let waiting = id.map { #","waitingID":"\#($0)""# } ?? ""
            let row = #"{"id":"7-10","provider":"claude","project":"/work","title":"Claude","state":"\#(state)","waitingText":"Example request","activityState":"\#(state)","activityObservedAt":\#(seconds),"explanation":"","location":{"id":"p","window":"w","tab_index":0,"pane_index":0}\#(waiting)}"#
            return [try JSONDecoder().decode(AgentSession.self, from: Data(row.utf8))]
        }
        var tracker = AgentNotificationTracker(startedAt: Date(timeIntervalSince1970: 0))
        func observe(_ sessions: [AgentSession], _ seconds: Double) -> [AgentNotificationReason] {
            tracker.observe(sessions, now: Date(timeIntervalSince1970: seconds)).map(\.1)
        }
        XCTAssertEqual(observe(try sample("Working", id: nil, at: 100), 100), [])
        XCTAssertEqual(observe(try sample("Approval", id: nil, at: 105), 105), [.approval])
        XCTAssertEqual(observe(try sample("Approval", id: "t1", at: 110), 110), [], "The first ID arriving is not a new request")
        XCTAssertEqual(observe(try sample("Approval", id: "t1", at: 115), 115), [])
        XCTAssertEqual(observe(try sample("Approval", id: "t2", at: 120), 120), [.approval], "A different call is a new request")
    }

    func testAlertStaysUntilItsSessionIsOpenedMovesOnOrEnds() throws {
        func state(_ state: String, id: String = "7-10", focused: Bool = false) throws -> [AgentSession] {
            let row = #"{"id":"\#(id)","provider":"codex","project":"/work","title":"Codex","state":"\#(state)","explanation":"","location":null,"focused":\#(focused)}"#
            return [try JSONDecoder().decode(AgentSession.self, from: Data(row.utf8))]
        }
        let done = try alert(.replyReady), question = try alert(.question), approval = try alert(.approval), blocked = try alert(.blocked)
        XCTAssertTrue(done.isCurrent(in: try state("New reply")))
        XCTAssertFalse(done.isCurrent(in: try state("Opened")), "Viewing the pane ends a Done alert")
        XCTAssertFalse(done.isCurrent(in: try state("Working")), "So does new work")
        XCTAssertFalse(done.isCurrent(in: try state("New reply", id: "9-1")), "And the session ending")
        XCTAssertTrue(question.isCurrent(in: try state("Question")), "An unfocused question waits")
        XCTAssertFalse(question.isCurrent(in: try state("Question", focused: true)), "Viewing the pane clears a Question alert")
        XCTAssertFalse(approval.isCurrent(in: try state("Approval", focused: true)), "Viewing the pane clears an Approval alert")
        XCTAssertFalse(blocked.isCurrent(in: try state("Blocked", focused: true)), "Viewing the pane clears a Blocked alert")
        XCTAssertFalse(question.isCurrent(in: try state("Working")))
        for unproven in ["Unknown", "Untracked"] {
            XCTAssertTrue(question.isCurrent(in: try state(unproven)), "\(unproven) is no evidence the user acted")
            XCTAssertFalse(question.isCurrent(in: try state(unproven, focused: true)), "Viewing the pane clears even when activity is \(unproven)")
        }
    }

    func testNotificationClicksOpenTheAssociatedView() {
        let route = StatusService.notificationAction
        let banner = UNNotificationDefaultActionIdentifier
        XCTAssertEqual(route(banner, "agent", "7-10"), .openSession("7-10"))
        XCTAssertEqual(route(banner, nil, "7-10"), .openSession("7-10"), "Alerts delivered before kinds existed still jump")
        XCTAssertEqual(route(banner, "quota", nil), .providers)
        XCTAssertEqual(route(banner, "accountSignOut", nil), .accounts)
        XCTAssertEqual(route(banner, "test", nil), .menu)
        XCTAssertNil(route(UNNotificationDismissActionIdentifier, "agent", "7-10"))
        XCTAssertNil(route("aifleet.history", "agent", "7-10"), "Buttons from 1.5 banners are gone")
    }

    @MainActor
    func testChangingThePollIntervalReschedulesTheSameRunningEngine() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("engine")
        let script = #"""
        #!/bin/sh
        count=0
        while IFS= read -r request; do
            count=$((count+1))
            printf '{"protocol":1,"requestID":%s,"kind":"snapshot","observedAt":%s,"sessions":[]}\n' "$count" "$count"
        done
        """#
        try (script + "\n").write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let service = AgentSessionsService(executableURL: executable)
        defer { service.stop() }
        service.setPollingInterval(10)
        service.start()
        for _ in 0..<100 where service.observedAt == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(service.observedAt, Date(timeIntervalSince1970: 1))

        service.setPollingInterval(1)
        let deadline = Date().addingTimeInterval(3)
        while service.observedAt == Date(timeIntervalSince1970: 1), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(service.observedAt, Date(timeIntervalSince1970: 2))
    }

    @MainActor
    func testReopeningWaitsForThePreviousEngineToExit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("engine")
        let log = directory.appendingPathComponent("lifecycle")
        let release = directory.appendingPathComponent("release")
        let script = #"""
        #!/bin/sh
        cd "$(dirname "$0")" || exit 1
        printf 'start\n' >> lifecycle
        if IFS= read -r request; then
            printf 'read\n' >> lifecycle
            while ! test -f release; do sleep 0.02; done
        fi
        while IFS= read -r request; do :; done
        printf 'exit\n' >> lifecycle
        """# + "\n"
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        func events() -> [String] {
            ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        let service = AgentSessionsService(executableURL: executable)
        defer {
            if !FileManager.default.fileExists(atPath: release.path) {
                try? Data().write(to: release)
            }
            service.stop()
        }
        service.start()
        for _ in 0..<100 where events().count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(events(), ["start", "read"])
        service.stop()
        service.start()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(events(), ["start", "read"])
        try Data().write(to: release)
        for _ in 0..<100 where events().count < 5 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(events(), ["start", "read", "exit", "start", "read"])
        service.stop()
        for _ in 0..<100 where events().count < 6 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(events().last, "exit")
    }

    @MainActor
    func testSessionAlertsKeepReadingAfterMenuCloses() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("engine")
        let stopped = directory.appendingPathComponent("stopped")
        let script = #"""
        #!/bin/sh
        snapshot() {
            timestamp=$(/usr/bin/perl -MTime::HiRes=time -e 'printf "%.6f", time')
            printf '{"protocol":1,"requestID":%s,"kind":"snapshot","observedAt":%s,"sessions":[{"id":"7-10","provider":"codex","project":"/work/project","title":"Codex","state":"%s","explanation":"","answer":"%s","waitingText":"%s","activityState":"%s","activityObservedAt":%s,"location":{"id":"pane","window":"Client","tab_index":0,"pane_index":0}}]}\n' "$1" "$timestamp" "$2" "$4" "$4" "$3" "$timestamp"
        }
        IFS= read -r request || exit 1
        snapshot 1 Working Working
        IFS= read -r request || exit 1
        snapshot 2 Opened 'New reply'
        IFS= read -r request || exit 1
        snapshot 3 Approval Approval 'Bash: make check'
        IFS= read -r request || exit 1
        snapshot 4 Working Working
        while IFS= read -r request; do :; done
        touch "$(dirname "$0")/stopped"
        """#
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let service = AgentSessionsService(executableURL: executable)
        service.minimumReplyTurnDuration = 0
        var alerts: [AgentNotificationReason] = []
        var retired: [String] = []
        service.onAlertsRetired = { retired += $0 }
        service.setPollingInterval(1)
        service.setNotificationsEnabled(true) { alerts.append($0.reason) }
        defer { service.setNotificationsEnabled(false); service.stop() }
        for _ in 0..<100 where service.sessions.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(service.sessions.first?.state, "Working")
        XCTAssertTrue(alerts.isEmpty)
        service.start()
        service.stop()
        for _ in 0..<300 where alerts.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        service.setPollingInterval(10)
        XCTAssertFalse(service.isVisible)
        XCTAssertEqual(alerts, [.replyReady])
        service.refresh(force: true)
        for _ in 0..<100 where alerts.count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(alerts, [.replyReady, .approval])
        XCTAssertEqual(service.alerts.map(\.reason), [.approval], "A session keeps only its newest alert")
        XCTAssertTrue(retired.isEmpty, "A replaced alert reuses its notification instead of withdrawing it")
        service.refresh(force: true)
        for _ in 0..<100 where retired.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(retired, ["7-10"], "New work withdraws the delivered notification")
        XCTAssertTrue(service.alerts.isEmpty)
        service.setNotificationsEnabled(false)
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: stopped.path) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: stopped.path))
    }

    @MainActor
    func testNotificationJumpResolvesExactSessionWithMenuClosed() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("engine")
        let rows = try JSONSerialization.jsonObject(with: Data(Self.rows.utf8))
        let rowJSON = String(decoding: try JSONSerialization.data(withJSONObject: rows), as: UTF8.self)
        let script = #"""
        #!/bin/sh
        IFS= read -r request || exit 1
        printf '%s\n' '{"protocol":1,"requestID":1,"kind":"snapshot","sessions":\#(rowJSON)}'
        IFS= read -r request || exit 0
        case "$request" in
            *'"sessionId":"7-10"'*) printf '%s\n' '{"protocol":1,"requestID":2,"kind":"jump","sessionID":"7-10","windowID":4242}' ;;
            *) printf '%s\n' '{"protocol":1,"requestID":2,"kind":"jump","error":"Wrong session"}' ;;
        esac
        while IFS= read -r request; do :; done
        """#
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

        let live = AgentSessionsService(executableURL: executable)
        var didOpen = false
        live.jumpFromNotification("7-10") { error, window in
            XCTAssertNil(error)
            XCTAssertEqual(window, 4242, "The notification click needs the window to reveal its Space")
            didOpen = true
        }
        for _ in 0..<100 where !didOpen { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(didOpen)
        XCTAssertFalse(live.isVisible)
        XCTAssertNil(live.jumpingID)

        let expired = AgentSessionsService(executableURL: executable)
        var error: String?
        expired.jumpFromNotification("7-09") { error = $0; XCTAssertNil($1) }
        for _ in 0..<100 where error == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(error, "This session has ended or its iTerm2 pane could not be found.")
        XCTAssertNil(expired.selectedID)
    }

    @MainActor
    func testProcessInventoryArrivesWhileActivityIsPending() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("engine")
        let rows = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: Data(Self.rows.utf8)))
        let rowJSON = String(decoding: rows, as: UTF8.self)
        let script = """
        #!/bin/sh
        IFS= read -r refresh || exit 0
        printf '%s\\n' '{"protocol":1,"requestID":1,"kind":"inventory","observedAt":1800000000,"linking":true,"sessions":\(rowJSON)}'
        IFS= read -r jump || exit 0
        printf '%s\\n' '{"protocol":1,"requestID":2,"kind":"jump","windowID":4}'
        printf '%s\\n' '{"protocol":1,"requestID":1,"kind":"snapshot","observedAt":1800000001,"warning":"Some panes timed out.","continueRefresh":true,"sessions":\(rowJSON)}'
        IFS= read -r rest || exit 0
        printf '%s\\n' '{"protocol":1,"requestID":3,"kind":"snapshot","observedAt":1800000002,"sessions":\(rowJSON)}'
        while IFS= read -r rest; do :; done
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

        let service = AgentSessionsService(executableURL: executable)
        defer { service.stop() }
        service.setPollingInterval(10)
        service.start()
        for _ in 0..<100 where !service.isLinking { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(service.isLinking)
        XCTAssertFalse(service.isLoading)
        XCTAssertEqual(service.sessions.count, 2)
        service.jump(to: try XCTUnwrap(service.sessions.first))
        for _ in 0..<100 where service.warning == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNil(service.jumpError)
        XCTAssertFalse(service.isLinking)
        XCTAssertEqual(service.warning, "Some panes timed out.")
        XCTAssertEqual(service.sessions.count, 2)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(service.observedAt, Date(timeIntervalSince1970: 1800000001),
                       "A partial read must not bypass the configured poll interval")
        service.setPollingInterval(1)
        let completed = Date(timeIntervalSince1970: 1800000002)
        for _ in 0..<300 where service.observedAt != completed { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(service.observedAt, completed)
        XCTAssertNil(service.warning)
    }

    @MainActor
    func testBundledProtocolRefreshJumpFailureAndClose() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("engine")
        // A real pipe consumer exercises framing, independent request IDs and graceful EOF.
        let compact = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: Data(Self.rows.utf8)))
        let rowJSON = String(decoding: compact, as: UTF8.self)
        let script = """
        #!/bin/sh
        IFS= read -r first || exit 0
        printf '%s\\n' '{"protocol":1,"requestID":1,"kind":"snapshot","observedAt":1800000000,"sessions":\(rowJSON)}'
        IFS= read -r second || exit 0
        printf '%s\\n' '{"protocol":1,"requestID":2,"kind":"jump","error":"Session exited; refresh Agents"}'
        IFS= read -r third || exit 0
        printf '%s\\n' '{"protocol":1,"requestID":3,"kind":"snapshot","error":"iTerm2 unavailable"}'
        while IFS= read -r rest; do :; done
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let service = AgentSessionsService(executableURL: executable)
        defer { service.stop() }
        service.start()
        for _ in 0..<100 where service.sessions.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(service.sessions.count, 2)
        XCTAssertFalse(service.isLoading)
        let contract = try XCTUnwrap(service.contracts.first)
        XCTAssertEqual(contract.pid, 7)
        XCTAssertEqual(contract.workTimeSource, .observed)
        XCTAssertEqual(contract.lastMessageAt, Date(timeIntervalSince1970: 1799999990))
        XCTAssertEqual(contract.state, .working)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let host = NSHostingController(rootView: MenuAgentsSection(service: service).frame(width: 354))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 354, height: 700),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.contentViewController = host
            host.view.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.view.fittingSize.width, 354, accuracy: 1)
            XCTAssertLessThan(host.view.fittingSize.height, NSScreen.main?.visibleFrame.height ?? 1000)
            if let capture = ProcessInfo.processInfo.environment["FLEET_UI_CAPTURE_DIR"],
               let bitmap = host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds) {
                host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to:
                    URL(fileURLWithPath: capture).appendingPathComponent("agents-\(appearance.rawValue).png"))
            }
            window.contentViewController = nil
        }
        let session = try XCTUnwrap(service.sessions.first)
        service.jump(to: session)
        for _ in 0..<100 where service.jumpError == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(service.jumpError, "Session exited; refresh Agents")
        XCTAssertNil(service.jumpingID)
        XCTAssertTrue(service.isVisible, "Jump must keep the overview alive")
        service.refresh(force: true)
        for _ in 0..<100 where service.error == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(service.error, "iTerm2 unavailable")
        XCTAssertTrue(service.isStale)
        XCTAssertEqual(service.contracts.first?.state, .stale)
        XCTAssertNil(service.contracts.first?.workingDuration(at: Date()))
        XCTAssertEqual(service.sessions.count, 2, "An unavailable scan must retain the last snapshot")
        service.stop()
        XCTAssertFalse(service.isVisible)
        XCTAssertEqual(service.sessions.count, 2, "Keep the last snapshot for reopening")
    }

    // From Contents/MacOS macOS lists the engine as a second AI Fleet with the app's identifier.
    func testTheBundledEngineIsTakenOnlyFromHelpers() throws {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".app")
        defer { try? FileManager.default.removeItem(at: bundle) }
        func place(_ folder: String) throws -> URL {
            let file = bundle.appendingPathComponent("Contents/\(folder)/fleet-session-engine")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: Data(), attributes: [.posixPermissions: 0o755]))
            return file
        }
        _ = try place("MacOS")
        XCTAssertNil(AgentSessionsService.bundledEngine(in: bundle))
        let helper = try place("Helpers")
        XCTAssertEqual(AgentSessionsService.bundledEngine(in: bundle)?.path, helper.path)
    }

    @MainActor
    func testMissingEngineIsVisibleAndDoesNotInventEmptySuccess() {
        let service = AgentSessionsService(executableURL: URL(fileURLWithPath: "/missing/fleet-session-engine"))
        service.start()
        defer { service.stop() }
        XCTAssertNotNil(service.error)
        XCTAssertTrue(service.isStale)
        XCTAssertFalse(service.isLoading)
    }

    func testIdleRetiresReplyAlertsAndTTLExpiresAllAgentAlerts() throws {
        let firedAt = Date(timeIntervalSince1970: 1000)
        func session(state: String) throws -> AgentSession {
            let row = #"{"id":"7-10","provider":"qwen","project":"/work/project","title":"Qwen","state":"\#(state)","explanation":"","location":{"id":"pane","window":"Work","tab_index":0,"pane_index":0}}"#
            return try JSONDecoder().decode(AgentSession.self, from: Data(row.utf8))
        }
        let replyAlert = AgentAlert(id: "r", session: try session(state: "New reply"), reason: .replyReady, date: firedAt)
        XCTAssertTrue(replyAlert.isCurrent(in: [try session(state: "New reply")]))
        XCTAssertFalse(replyAlert.isCurrent(in: [try session(state: "Idle")]), "Idle state must retire replyReady banners")
        XCTAssertFalse(replyAlert.isCurrent(in: [try session(state: "Opened")]))
        XCTAssertFalse(replyAlert.isExpired(at: firedAt.addingTimeInterval(599), ttl: 600))
        XCTAssertTrue(replyAlert.isExpired(at: firedAt.addingTimeInterval(600), ttl: 600))
        XCTAssertFalse(replyAlert.isExpired(at: firedAt.addingTimeInterval(3600), ttl: 0), "TTL 0 means never expire")

        for reason in [AgentNotificationReason.approval, .question, .blocked] {
            let urgent = AgentAlert(id: "u", session: try session(state: reason.rawValue), reason: reason, date: firedAt)
            XCTAssertFalse(urgent.isExpired(at: firedAt.addingTimeInterval(599), ttl: 600))
            XCTAssertTrue(urgent.isExpired(at: firedAt.addingTimeInterval(600), ttl: 600),
                          "All agent alerts expire after the agent TTL so Notification Center stays clean")
            XCTAssertFalse(urgent.isExpired(at: firedAt.addingTimeInterval(3600), ttl: 0))
        }
    }

    func testShortTurnFilterSkipsFastRepliesButNeverDelaysUrgentAlerts() throws {
        let start = Date(timeIntervalSince1970: 100)
        var tracker = AgentNotificationTracker(startedAt: start, minimumReplyTurnDuration: 15)
        func sample(_ activity: String, at seconds: Double, workStartedAt: Double? = nil) throws -> [AgentNotificationReason] {
            var row: [String: Any] = [
                "id": "q-1", "provider": "qwen", "project": "/work/project", "title": "Qwen",
                "state": activity, "activityState": activity, "explanation": "", "activityObservedAt": seconds,
                "location": ["id": "pane", "window": "Work", "tab_index": 0, "pane_index": 0]
            ]
            row["waitingText"] = "Example request"
            if let workStartedAt { row["workStartedAt"] = workStartedAt }
            let session = try JSONDecoder().decode(AgentSession.self, from: JSONSerialization.data(withJSONObject: row))
            return tracker.observe([session], now: Date(timeIntervalSince1970: seconds + 1)).map(\.1)
        }

        // Fast 5-second turn: replyReady suppressed.
        XCTAssertEqual(try sample("Working", at: 101), [])
        XCTAssertEqual(try sample("New reply", at: 106), [])

        // Approval after 3 seconds: ALWAYS fires immediately!
        XCTAssertEqual(try sample("Working", at: 110), [])
        XCTAssertEqual(try sample("Approval", at: 113), [.approval])

        // Long 20-second turn: replyReady fires normally.
        XCTAssertEqual(try sample("Working", at: 120, workStartedAt: 100), [])
        XCTAssertEqual(try sample("New reply", at: 125), [.replyReady])
    }

    @MainActor
    func testNotificationIdentifiersAreDeterministicAndDefaultsMatchAntiClutterSpec() {
        let suite = TestDefaults.suite("anti-clutter-defaults")
        let defaults = UserDefaults(suiteName: suite)!
        defer { TestDefaults.remove(suite, from: defaults) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.agentNotifyOnReplyReady)
        XCTAssertEqual(settings.agentAlertTTLMinutes, 10)
        XCTAssertEqual(settings.quotaAlertTTLMinutes, 30)

        XCTAssertEqual(NotificationService.quotaIdentifier(scope: "codex:1", windowID: "5h"), "aifleet-quota-codex:1-5h")
        let scope = AccountLoginScope(provider: "claude", directory: nil)
        XCTAssertEqual(NotificationService.signOutIdentifier(scope: scope), "aifleet-signout-\(scope.key)")

        let now = Date(timeIntervalSince1970: 10_000)
        let delivered: [(identifier: String, date: Date)] = [
            ("aifleet-agent-fresh", now.addingTimeInterval(-599)),
            ("aifleet-agent-expired", now.addingTimeInterval(-600)),
            ("aifleet-quota-fresh", now.addingTimeInterval(-1799)),
            ("aifleet-quota-expired", now.addingTimeInterval(-1800)),
            ("aifleet-signout-expired", now.addingTimeInterval(-1800)),
            ("aifleet-drain-legacy", now.addingTimeInterval(-1800)),
            ("aifleet-test-expired", now.addingTimeInterval(-300)),
            ("other-app-id", now.addingTimeInterval(-9999))
        ]
        XCTAssertEqual(
            NotificationService.expiredNotificationIdentifiers(delivered: delivered, now: now, agentTTL: 600, quotaTTL: 1800),
            ["aifleet-agent-expired", "aifleet-quota-expired", "aifleet-signout-expired", "aifleet-drain-legacy", "aifleet-test-expired"]
        )
        XCTAssertEqual(
            NotificationService.expiredNotificationIdentifiers(delivered: delivered, now: now, agentTTL: 0, quotaTTL: 0),
            ["aifleet-drain-legacy", "aifleet-test-expired"],
            "Never disables agent and quota TTLs while still sweeping legacy drain and test banners"
        )
    }
}
