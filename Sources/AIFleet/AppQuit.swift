import AppKit

/// Quits the app when it receives the TERM signal, the same way its Quit command does: polling
/// stops and work already sent is saved before the process ends.
///
/// This is how the installer asks a running AI Fleet to quit. It needs no Apple events and no
/// macOS permission, and it is addressed to one process. The bundle says that it does this with
/// `AIFleetQuitsOnTERM` in its Info.plist, which is what the installer reads.
enum TermSignalQuit {
    static let bundleKey = "AIFleetQuitsOnTERM"
    private static var source: DispatchSourceSignal?

    /// `quit` runs on the main thread for every TERM signal the process receives.
    static func install(_ quit: @escaping @MainActor () -> Void) {
        // A handler that does nothing keeps the signal from ending the process, and the source
        // below still sees it. Unlike SIG_IGN, a handler is not inherited by the programs this
        // app starts, so stopping them with TERM keeps working.
        var action = sigaction()
        action.__sigaction_u.__sa_handler = { _ in }
        sigemptyset(&action.sa_mask)
        action.sa_flags = SA_RESTART
        sigaction(SIGTERM, &action, nil)

        source?.cancel()
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global(qos: .userInitiated))
        source.setEventHandler {
            // Quitting waits in a nested run loop for work on the main queue. Started from a block
            // of the main queue itself, it would wait for ever, because that queue runs one block
            // at a time. The run loop therefore calls it directly, as it does for the Quit command.
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { quit() } }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        source.resume()
        self.source = source
    }

    /// What the app does on TERM: quit like its Quit command. A question that is still open in a
    /// modal window would hold the quit back, so it is closed first and counts as not answered:
    /// every such window treats that as "no".
    @MainActor
    static func quitClosingOpenQuestions(attemptsLeft: Int = 100) {
        guard NSApp.modalWindow != nil, attemptsLeft > 0 else { return NSApp.terminate(nil) }
        NSApp.abortModal()
        // The window closes when control is back in its own loop; look again a moment later.
        let timer = Timer(timeInterval: 0.05, repeats: false) { _ in
            MainActor.assumeIsolated { quitClosingOpenQuestions(attemptsLeft: attemptsLeft - 1) }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Gives TERM its usual meaning back.
    static func remove() {
        source?.cancel()
        source = nil
        signal(SIGTERM, SIG_DFL)
    }
}

/// The one way the app ends: stop what polls, let work that was already sent finish and be
/// saved, then let AppKit quit. A second request while the first still waits changes nothing.
@MainActor
final class QuitGate {
    private(set) var terminating = false

    func shouldTerminate(stop: () -> Void, finish: @escaping @MainActor () async -> Void,
                         reply: @escaping @MainActor (Bool) -> Void) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true
        stop()
        Task { @MainActor in
            await finish()
            reply(true)
        }
        return .terminateLater
    }
}
