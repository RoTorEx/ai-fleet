import Foundation

extension URLSession {
    static func quotaSession(delegate: URLSessionDelegate? = nil, resourceTimeout: TimeInterval = 45) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = resourceTimeout
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    func quotaData(for request: URLRequest, delegate: URLSessionTaskDelegate? = nil) async throws -> (Data, URLResponse) {
        let maximumBytes = 1_048_576
        let (bytes, response) = try await self.bytes(for: request, delegate: delegate)
        guard response.expectedContentLength <= maximumBytes else {
            bytes.task.cancel()
            throw URLError(.dataLengthExceedsMaximum)
        }
        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        for try await byte in bytes {
            guard data.count < maximumBytes else {
                bytes.task.cancel()
                throw URLError(.dataLengthExceedsMaximum)
            }
            data.append(byte)
        }
        return (data, response)
    }
}

/// Automatic quota checks can share HTTP concurrency while their native CLI
/// children take turns. The caller runs this on a background thread.
enum NativeQuotaWork {
    private static let lock = NSLock()

    static func run<T>(_ work: () throws -> T) rethrows -> T {
        try lock.withLock(work)
    }
}

/// Keeps subprocess and network bursts bounded while applying results as each account finishes.
@MainActor
enum QuotaRefreshBatch {
    static let maximumInFlight = 2

    static func run<Input, Output>(_ inputs: [Input], measure: @escaping @MainActor (Input) async -> Output,
                                   apply: (Input, Output) -> Void) async {
        guard !Task.isCancelled else { return }
        await withTaskGroup(of: (Int, Output).self) { group in
            var next = inputs.indices.makeIterator()
            func enqueueNext() {
                guard let index = next.next() else { return }
                let input = inputs[index]
                group.addTask { (index, await measure(input)) }
            }
            for _ in 0..<min(maximumInFlight, inputs.count) { enqueueNext() }
            for await (index, output) in group {
                guard !Task.isCancelled else { break }
                apply(inputs[index], output)
                enqueueNext()
            }
        }
    }
}
