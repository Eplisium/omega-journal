import Foundation

// MARK: - Cancellable callback work (speech recognition)

/// Bridges a callback-based job (an `SFSpeechRecognitionTask`) into async
/// code so that cancelling the awaiting task cancels the job itself and
/// returns at once with `CancellationError`. The result is delivered once;
/// late callbacks are ignored.
public enum CancellableRecognition {
    private final class State<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        private var cancelAction: (() -> Void)?
        private var finished = false
        private var cancelled = false

        func install(_ c: CheckedContinuation<T, Error>) {
            lock.lock()
            if cancelled || finished {
                lock.unlock()
                c.resume(throwing: CancellationError())
                return
            }
            continuation = c
            lock.unlock()
        }

        func setCancelAction(_ action: @escaping () -> Void) {
            lock.lock()
            if cancelled {
                lock.unlock()
                action()
                return
            }
            if finished { lock.unlock(); return }
            cancelAction = action
            lock.unlock()
        }

        func finish(_ result: Result<T, Error>) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let c = continuation
            continuation = nil
            cancelAction = nil
            lock.unlock()
            c?.resume(with: result)
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let action = cancelAction
            cancelAction = nil
            let c = finished ? nil : continuation
            continuation = nil
            finished = true
            lock.unlock()
            action?()
            c?.resume(throwing: CancellationError())
        }
    }

    /// `start` begins the job, hands it a `finish` callback, and returns how
    /// to cancel it.
    public static func run<T: Sendable>(
        _ start: (@escaping @Sendable (Result<T, Error>) -> Void) -> (() -> Void)
    ) async throws -> T {
        let state = State<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
                state.install(c)
                let cancel = start { state.finish($0) }
                state.setCancelAction(cancel)
            }
        } onCancel: {
            state.cancel()
        }
    }
}
