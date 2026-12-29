import Foundation

// GCD serial queues can change threads. The interpreter never leaves this worker.
final class PythonWorker {
    static let shared = PythonWorker()
    private let condition = NSCondition()
    private struct Job {
        let signal: Progress
        let run: () -> Void
        let cancel: () -> Void
    }
    private var jobs: [Job] = []

    private init() {
        let thread = Thread { [self] in
            while true {
                condition.lock()
                while jobs.isEmpty { condition.wait() }
                let job = jobs.removeFirst()
                condition.unlock()
                autoreleasepool { job.run() }
            }
        }
        thread.name = "PianoFlow.CPython"
        thread.stackSize = 8 * 1024 * 1024
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    // A checked continuation does not inherit Task cancellation on this thread.
    // Signal cooperatively; never interrupt CPython while it owns borrowed data.
    func run<T>(_ action: @escaping (_ check: () throws -> Void) throws -> T) async throws -> T {
        let signal = Progress(totalUnitCount: 1)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let job = Job(signal: signal, run: {
                    func check() throws {
                        if signal.isCancelled { throw CancellationError() }
                    }
                    continuation.resume(with: Result {
                        try check()
                        return try action(check)
                    })
                }, cancel: { continuation.resume(throwing: CancellationError()) })
                condition.lock()
                // Cancellation may have happened before the job was enqueued.
                if signal.isCancelled {
                    condition.unlock()
                    job.cancel()
                    return
                }
                jobs.append(job)
                condition.signal()
                condition.unlock()
            }
        } onCancel: {
            signal.cancel()
            // A different window may be rendering for minutes. Whichever
            // side dequeues the job owns the continuation; once running, only
            // the worker may finish it and release its temporary inputs.
            condition.lock()
            let pending = jobs.firstIndex { $0.signal === signal }.map { jobs.remove(at: $0) }
            condition.unlock()
            pending?.cancel()
        }
    }
}
