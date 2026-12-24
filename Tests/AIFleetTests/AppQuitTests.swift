import XCTest
@testable import AIFleet

final class AppQuitTests: XCTestCase {
    private final class Seen: @unchecked Sendable {
        var asked = 0
        var mainQueueRan = false
        var mainQueueRanWhileQuitting = false
    }

    /// The installer asks a running app to quit with TERM. The signal must reach the app's own
    /// quit instead of ending the process, and must still end the programs the app starts.
    /// XCTest calls this from the run loop, not from the main queue, as AppKit calls the app.
    func testATermSignalAsksForTheOrdinaryQuitAndIsNotInheritedByStartedPrograms() throws {
        let seen = Seen()
        let twice = expectation(description: "both signals asked for a quit")
        TermSignalQuit.install {
            seen.asked += 1
            if seen.asked == 1 {
                // Quitting waits in a nested run loop for work that runs on the main queue, as
                // AppKit does between "terminate later" and the answer. That work must get its turn.
                Task { @MainActor in seen.mainQueueRan = true }
                let limit = Date().addingTimeInterval(3)
                while !seen.mainQueueRan, Date() < limit {
                    RunLoop.main.run(mode: .modalPanel, before: Date().addingTimeInterval(0.05))
                }
                seen.mainQueueRanWhileQuitting = seen.mainQueueRan
            }
            if seen.asked == 2 { twice.fulfill() }
        }
        defer { TermSignalQuit.remove() }
        kill(getpid(), SIGTERM)
        // Two signals in quick succession may be reported together, so the second is sent later.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { kill(getpid(), SIGTERM) }
        wait(for: [twice], timeout: 10)
        XCTAssertEqual(seen.asked, 2, "This process is still here, and every signal asked once")
        XCTAssertTrue(seen.mainQueueRanWhileQuitting, "A quit that waits for the main queue must not be started from it")

        // A program started afterwards ends on TERM as usual.
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        child.terminate()
        child.waitUntilExit()
        XCTAssertEqual(child.terminationReason, .uncaughtSignal)
        XCTAssertEqual(child.terminationStatus, SIGTERM)
    }

    func testTheBundleTellsTheInstallerThatItQuitsOnTerm() throws {
        let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("AppBundle/Info.plist")
        let values = try XCTUnwrap(NSDictionary(contentsOf: plist))
        XCTAssertEqual(values[TermSignalQuit.bundleKey] as? Bool, true)
    }

    /// Quitting stops polling at once, waits for work already sent, answers once, and a second
    /// request while the first waits neither stops nor answers again.
    @MainActor
    func testQuittingWaitsForSentWorkAndAnswersOnce() async {
        let gate = QuitGate()
        var stops = 0, answers: [Bool] = []
        var saved = false
        let finished = expectation(description: "answered")
        let (release, releaseNow) = AsyncStream<Void>.makeStream()
        func ask() -> NSApplication.TerminateReply {
            gate.shouldTerminate(stop: { stops += 1 }, finish: {
                for await _ in release { break }
                saved = true
            }, reply: {
                XCTAssertTrue(saved, "The answer comes only after the sent work was saved")
                answers.append($0)
                finished.fulfill()
            })
        }
        XCTAssertFalse(gate.terminating)
        XCTAssertEqual(ask(), .terminateLater)
        XCTAssertEqual(stops, 1, "Polling stops before anything is awaited")
        XCTAssertTrue(gate.terminating)
        XCTAssertEqual(ask(), .terminateLater)
        await Task.yield()
        XCTAssertTrue(answers.isEmpty, "Nothing is answered while the work is unfinished")
        releaseNow.yield()
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(answers, [true])
    }
}
