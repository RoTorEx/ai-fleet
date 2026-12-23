import Foundation

/// Runs one child process to its end and never waits longer than asked.
///
/// The exit is taken from the process's own termination handler, set before the process starts,
/// so an exit cannot be missed however early it comes. Waiting with `waitUntilExit` on another
/// thread has been seen never to return although the child was gone: that thread stayed for the
/// life of the app, and a save that had finished was reported as failed.
enum BoundedProcess {
    enum Ending: Equatable {
        /// The process ended by itself with this status.
        case exited(Int32)
        /// The process could not be started.
        case notStarted
        /// The process did not end in time and was stopped. What it did before that is unknown.
        case stopped
    }

    /// Starts `process`, gives it `input` on standard input and waits for its exit.
    /// A process that had to be stopped is gone by the time this returns.
    static func run(_ process: Process, input: Data? = nil, timeout: TimeInterval) -> Ending {
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        let pipe = input == nil ? nil : Pipe()
        if let pipe { process.standardInput = pipe }
        do { try process.run() } catch { return .notStarted }
        if let pipe, let input {
            let handle = pipe.fileHandleForWriting
            // Only the child reads: once it is gone, a write fails instead of waiting for a reader.
            try? pipe.fileHandleForReading.close()
            // A child that exits without reading must neither raise a signal nor end Fleet.
            _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
            // Written aside, so a child that never reads cannot hold the caller past the timeout.
            // The write ends when the child has read it all or has exited.
            DispatchQueue.global(qos: .utility).async {
                try? handle.write(contentsOf: input)
                try? handle.close()
            }
        }
        if exited.wait(timeout: .now() + timeout) == .success { return .exited(process.terminationStatus) }
        process.terminate()
        if exited.wait(timeout: .now() + 0.5) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
            _ = exited.wait(timeout: .now() + 1)
        }
        return .stopped
    }
}
