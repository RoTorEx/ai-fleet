import Foundation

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
