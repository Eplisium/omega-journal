import Foundation

/// A hand-driven stand-in for `Task.sleep`: every `sleep(_:)` call suspends
/// until the test calls `releaseAll()` (or the sleeping task is cancelled).
/// Lets timer code run on a fake clock without waiting in real time.
nonisolated final class TestSleepGate: @unchecked Sendable {
    private struct Waiter {
        let id: Int
        let duration: Duration
        let continuation: CheckedContinuation<Void, Never>
    }

    private let lock = NSLock()
    private var waiters: [Waiter] = []
    private var cancelled: Set<Int> = []
    private var nextID = 0

    /// Durations of the sleeps currently waiting, oldest first.
    var pending: [Duration] { lock.withLock { waiters.map(\.duration) } }

    func sleep(_ duration: Duration) async {
        let id: Int = lock.withLock { nextID += 1; return nextID }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow: Bool = lock.withLock {
                    if cancelled.remove(id) != nil { return true }
                    waiters.append(Waiter(id: id, duration: duration, continuation: continuation))
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        } onCancel: {
            self.resume(id: id)
        }
    }

    /// Ends every waiting sleep.
    func releaseAll() {
        let all: [Waiter] = lock.withLock { defer { waiters.removeAll() }; return waiters }
        for waiter in all { waiter.continuation.resume() }
    }

    private func resume(id: Int) {
        let waiter: Waiter? = lock.withLock {
            guard let index = waiters.firstIndex(where: { $0.id == id }) else {
                cancelled.insert(id)   // cancelled before it registered
                return nil
            }
            return waiters.remove(at: index)
        }
        waiter?.continuation.resume()
    }
}
