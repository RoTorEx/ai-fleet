import Foundation
import Darwin

enum CodexAccountUsageReaderError: Error, Equatable {
    case codexUnavailable
    case launchFailed
    case timedOut
    case invalidResponse
    case server(String)
}

struct CodexAccountUsageReader {
    var executableURL: URL? = ProviderCatalog.executableURL(for: ProviderCatalog.codex)
    var timeout: TimeInterval = 15
    var profileDirectory: URL? = nil

    func refreshAuthentication() throws {
        let response = try exchange(#"{"method":"account/read","id":1,"params":{"refreshToken":true}}"#)
        guard let reply = try JSONSerialization.jsonObject(with: response) as? [String: Any],
              reply["result"] is [String: Any] else {
            throw CodexAccountUsageReaderError.invalidResponse
        }
    }

    private func exchange(_ request: String) throws -> Data {
        try NativeQuotaWork.run {
            try CodexCredentialAccess.perform(scope: profileDirectory?.standardizedFileURL.path ?? "native") {
                try exchangeExclusively(request)
            }
        }
    }

    private func exchangeExclusively(_ request: String) throws -> Data {
        guard let executableURL else { throw CodexAccountUsageReaderError.codexUnavailable }

        let process = Process()
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        let responseReady = DispatchSemaphore(value: 0)
        let exited = DispatchSemaphore(value: 0)
        let collector = CodexUsageResponseCollector()

        process.executableURL = executableURL
        process.arguments = profileDirectory == nil ? ["app-server"]
            : ["-c", "cli_auth_credentials_store=\"file\"", "app-server"]
        var environment = ProcessInfo.processInfo.environment
        for key in ProviderConnection.global("codex").overrideKeys { environment.removeValue(forKey: key) }
        if let profileDirectory { environment["CODEX_HOME"] = profileDirectory.path }
        process.environment = environment
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        let input = inputPipe.fileHandleForWriting
        _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.terminationHandler = { _ in responseReady.signal(); exited.signal() }

        let outputHandle = outputPipe.fileHandleForReading
        outputHandle.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty || collector.ingest(data) {
                responseReady.signal()
            }
        }

        do {
            try process.run()
        } catch {
            outputHandle.readabilityHandler = nil
            throw CodexAccountUsageReaderError.launchFailed
        }

        defer {
            outputHandle.readabilityHandler = nil
            try? input.close()
            if process.isRunning {
                process.terminate()
                if exited.wait(timeout: .now() + 1) != .success, process.isRunning {
                    // Only this reader's child: never signal a user session or a shared daemon.
                    kill(process.processIdentifier, SIGKILL)
                    _ = exited.wait(timeout: .now() + 0.2)
                }
            }
        }

        let requests = [
            #"{"method":"initialize","id":0,"params":{"clientInfo":{"name":"ai_fleet","title":"AI Fleet","version":"1.0.0"}}}"#,
            #"{"method":"initialized","params":{}}"#,
            request
        ].joined(separator: "\n") + "\n"
        do { try input.write(contentsOf: Data(requests.utf8)) }
        catch { throw CodexAccountUsageReaderError.invalidResponse }

        guard responseReady.wait(timeout: .now() + timeout) == .success else {
            throw CodexAccountUsageReaderError.timedOut
        }
        guard let response = collector.currentResponse() else {
            throw CodexAccountUsageReaderError.invalidResponse
        }
        return response
    }
}

private final class CodexUsageResponseCollector: @unchecked Sendable {
    private static let maximumResponseBytes = 2 * 1_048_576
    private let lock = NSLock()
    private var buffer = Data()
    private var response: Data?
    private var received = 0
    private var exceededLimit = false

    func currentResponse() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return response
    }

    func ingest(_ data: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard response == nil else { return true }
        guard !exceededLimit, data.count <= Self.maximumResponseBytes - received else {
            exceededLimit = true
            buffer.removeAll()
            return true
        }

        received += data.count
        buffer.append(data)
        var start = buffer.startIndex
        while let newline = buffer[start...].firstIndex(of: 0x0A) {
            let line = Data(buffer[start..<newline])
            start = newline + 1
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  (object["id"] as? NSNumber)?.intValue == 1 else {
                continue
            }
            response = line
            buffer.removeAll()
            return true
        }
        buffer.removeSubrange(..<start)
        return false
    }
}
