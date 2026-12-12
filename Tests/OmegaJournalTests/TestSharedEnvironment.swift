import Foundation
import os
import Testing
@testable import OmegaJournal

/// The run-wide throwaway journal root. `TestRunnerIsolation` (app target) is
/// the single source of truth: inside a test runner, the first thing that
/// resolves the journal location or the key (`DatabaseManager.defaultPaths()`,
/// `JournalCrypto.key()`, `fetchExistingAppKey()`) points the test-mode env vars
/// at `<tmp>/oj-tests-shared-<uid>-<checkout hash>/run-<pid>`, so `.shared`
/// singletons never reach the real journal or the real Keychain, whichever
/// suite asks first. No suite needs to "pin" anything any more.
///
/// A test that needs a journal of its own (asserts on empty lists, counts,
/// settings) uses `TestJournal` / `withTestJournal` (Support/TestJournal.swift),
/// whose folders live under `root/private/`, so the stale-run sweep removes
/// them even after a crash.
nonisolated enum TestSharedEnvironment {
    static let root: URL = {
        TestRunnerIsolation.ensure()
        removeLegacyRoots(in: FileManager.default.temporaryDirectory)
        let root = TestRunnerIsolation.fallbackDirectory()
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }()

    /// Kept for source compatibility: the isolation guard already runs on the
    /// first journal/key lookup. Calling it is harmless and creates `root`.
    static func pin() { _ = root }

    /// Older layouts: one `oj-tests-shared-<UUID>` folder per run (removed once
    /// a day old; a younger one may belong to a run of older code that is
    /// still going in another checkout), and `oj-test-runner-unpinned-<uid>`
    /// (finished runs removed).
    static func removeLegacyRoots(in temp: URL, olderThan age: TimeInterval = 86_400, now: Date = Date()) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: temp.path) else { return }
        for name in names {
            let url = temp.appendingPathComponent(name)
            if name.hasPrefix("oj-test-runner-unpinned-") {
                TestRunnerIsolation.removeStaleRuns(in: url)
                rmdir(url.path)   // only succeeds once no live run is left
                continue
            }
            guard name.hasPrefix("oj-tests-shared-") else { continue }
            let suffix = name.dropFirst("oj-tests-shared-".count)
            guard UUID(uuidString: String(suffix)) != nil else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
            if now.timeIntervalSince(modified) >= age { try? fm.removeItem(at: url) }
        }
    }
}

// MARK: - Process-wide lock state

/// FIFO async mutex shared across suites. Waiting suspends the task; it never
/// blocks the main thread, so main-actor tests can queue on it.
nonisolated final class TestAsyncMutex: @unchecked Sendable {
    private let lock = NSLock()
    private var held = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if held {
                waiters.append(continuation)
                lock.unlock()
            } else {
                held = true
                lock.unlock()
                continuation.resume()
            }
        }
    }

    func release() {
        lock.lock()
        if waiters.isEmpty {
            held = false
            lock.unlock()
        } else {
            let next = waiters.removeFirst()
            lock.unlock()
            next.resume()   // ownership passes straight to the next waiter
        }
    }
}

/// `.serialized` only orders tests inside one suite. `BiometricAuth.shared`
/// (the hidden-entries lock) is process-global, so a test that unlocks, or
/// that expects hidden entries to stay masked, races every other suite that
/// flips it while the full suite runs in parallel (`swift test` without
/// `--no-parallel`). Tag such suites with `.lockState`: each of their test
/// cases holds one process-wide mutex for its whole run, so no two of them
/// overlap, while every other suite still runs in parallel.
///
///     @Suite("Hidden entry masking", .serialized, .lockState)
///
/// Rule: any suite that calls `BiometricAuth.shared.setAuthenticatedForTesting`,
/// or asserts on hidden-entry masking through a `JournalViewModel`, carries it.
nonisolated struct LockStateTrait: SuiteTrait, TestTrait, TestScoping {
    static let mutex = TestAsyncMutex()

    var isRecursive: Bool { true }

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        // Suites themselves pass through; only each concrete test case locks.
        guard testCase != nil, !test.isSuite else {
            try await function()
            return
        }
        await Self.mutex.acquire()
        defer { Self.mutex.release() }
        try await function()
    }
}

extension Trait where Self == LockStateTrait {
    /// Run each test case exclusively with respect to `BiometricAuth.shared`.
    static var lockState: Self { LockStateTrait() }
}

// MARK: - Waiting without fixed sleeps

/// Polling helpers that replace fixed `Task.sleep`s around debounces and timers.
/// A fixed sleep is either too short on a loaded machine (flaky) or too long
/// everywhere else (slow); polling returns as soon as the condition holds.
/// Wall-clock budgets for perf guards. Thread Sanitizer instruments every memory
/// access and runs several times slower, so its CI job gets a wider budget; the
/// algorithmic checks (interaction counts, restyled ranges) stay exact.
enum PerfBudget {
    static let underThreadSanitizer = ProcessInfo.processInfo.environment["TSAN_OPTIONS"] != nil
    static let scale: Double = underThreadSanitizer ? 5 : 1

    static func seconds(_ base: Double) -> Double { base * scale }
    static func milliseconds(_ base: Int) -> Duration { .milliseconds(Int(Double(base) * scale)) }
}

enum TestWait {
    /// Polls `condition` until it is true or `timeout` passes. Returns the
    /// final value, so `#expect(await TestWait.until { … })` reads naturally.
    @discardableResult
    static func until(timeout: Duration = .seconds(10), every interval: Duration = .milliseconds(10),
                      _ condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition() {
            if clock.now >= deadline {
                // Past the deadline only because this task didn't get a turn? In a
                // parallel run ~1,000 main-actor tests share one queue, and a 10 ms
                // sleep can take 5-7 s to resume, so the work being waited for is
                // often already queued behind us. `Task.yield()` doesn't reliably
                // let it go first; a real sleep resumes behind every queued job.
                try? await Task.sleep(for: interval)
                return condition()
            }
            try? await Task.sleep(for: interval)
        }
        return true
    }

    /// The view model's queued autosave, if any. Capture it right after
    /// `vm.autoSave(_:)` and BEFORE the mutation under test, then await
    /// `settled(_:)`: the wait ends as soon as the debounce has fired or was
    /// cancelled, instead of sleeping past the 700 ms window.
    static func pendingAutosave(_ vm: JournalViewModel) -> Task<Void, Never>? {
        vm.saveDebounce
    }

    /// Waits until `task` finished (fired or cancelled), at most `timeout`.
    /// The watcher is detached, so it doesn't need a main-actor turn to notice:
    /// a parallel run can keep the main actor busy for seconds.
    @discardableResult
    static func settled(_ task: Task<Void, Never>?, timeout: Duration = .seconds(20)) async -> Bool {
        guard let task else { return true }
        let done = TestFlag()
        Task.detached { await task.value; done.set() }
        return await until(timeout: timeout) { done.value }
    }
}

/// A thread-safe boolean a helper task can flip.
nonisolated final class TestFlag: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)
    var value: Bool { state.withLock { $0 } }
    func set() { state.withLock { $0 = true } }
}

// MARK: - Wall clock

/// For tests whose code under test reads the wall clock itself (goals,
/// "today" windows) and can't take an injected date: crossing local midnight
/// between the test's `Date()` and the code's `Date()` flips the day.
enum TestClock {
    /// Seconds from `date` to the next local midnight in `calendar`.
    static func secondsUntilMidnight(from date: Date, calendar: Calendar = .current) -> TimeInterval {
        let start = calendar.startOfDay(for: date)
        guard let next = calendar.date(byAdding: .day, value: 1, to: start) else { return .infinity }
        return next.timeIntervalSince(date)
    }

    /// If midnight is less than `margin` away, waits until just after it, so
    /// the whole test body sees one calendar day. Costs nothing otherwise.
    static func awayFromMidnight(margin: TimeInterval = 15, calendar: Calendar = .current,
                                 now: () -> Date = Date.init) async {
        let remaining = secondsUntilMidnight(from: now(), calendar: calendar)
        guard remaining < margin else { return }
        try? await Task.sleep(for: .seconds(remaining + 1))
    }
}

extension TestClock {
    /// Synchronous `awayFromMidnight` for non-async tests (blocks at most
    /// `margin` + 1 s, and only in the seconds before local midnight).
    static func holdAwayFromMidnight(margin: TimeInterval = 15, calendar: Calendar = .current,
                                     now: () -> Date = Date.init) {
        let remaining = secondsUntilMidnight(from: now(), calendar: calendar)
        guard remaining < margin else { return }
        Thread.sleep(forTimeInterval: remaining + 1)
    }
}
