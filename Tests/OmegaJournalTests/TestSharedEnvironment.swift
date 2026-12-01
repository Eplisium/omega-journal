import Foundation
import os
import Testing
@testable import OmegaJournal

/// Where `.shared` singletons (DatabaseManager, ThemeManager, JournalCrypto's
/// test key) point during the test run. The test-mode env vars are process
/// global: a suite that points them into its own temp dir and then deletes
/// that dir breaks any suite whose `.shared` happens to open in between
/// (seen as a filtered parallel run failing in another suite). This directory
/// lives for the whole run and is never deleted mid-run.
///
/// Every suite calls `pin()` before it builds anything that may reach a
/// `.shared` singleton. A suite that needs a journal of its own (asserts on
/// empty lists, counts, settings) builds a private
/// `DatabaseManager(databasePath:attachmentsPath:)` and passes it to
/// `JournalViewModel(database:)`; it may delete that directory afterwards.
///
/// Layout: `<tmp>/oj-tests-shared-<uid>-<hash of this checkout>/run-<pid>`. The
/// parent is fixed per user and per checkout (git worktrees don't share it), and
/// each run removes the `run-*` folders of test processes that are no longer
/// alive, so runs stop leaving one `oj-tests-shared-<UUID>` folder behind each,
/// while two runs at the same time (two `swift test --filter` in one checkout)
/// still never share or delete each other's journal.
enum TestSharedEnvironment {
    static let root: URL = {
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appendingPathComponent(directoryName(), isDirectory: true)
        try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
        removeStaleRuns(in: parent)
        removeLegacyRoots(in: fm.temporaryDirectory)
        let root = parent.appendingPathComponent("run-\(getpid())", isDirectory: true)
        // A recycled pid's journal, key-less ciphertext and settings must not leak in.
        try? fm.removeItem(at: root)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }()

    /// Deletes `run-<pid>` folders whose process is gone (and anything else
    /// that isn't a live run's folder).
    static func removeStaleRuns(in parent: URL, isAlive: (pid_t) -> Bool = processIsAlive) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: parent.path) else { return }
        for name in names {
            if name.hasPrefix("run-"), let pid = pid_t(name.dropFirst(4)), pid != getpid(), isAlive(pid) { continue }
            if name == "run-\(getpid())" { continue }
            try? fm.removeItem(at: parent.appendingPathComponent(name))
        }
    }

    /// Older test runs left one `oj-tests-shared-<UUID>` folder each. Folders
    /// untouched for a day are removed (a younger one may belong to a run of
    /// older code that is still going in another checkout).
    static func removeLegacyRoots(in temp: URL, olderThan age: TimeInterval = 86_400, now: Date = Date()) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: temp.path) else { return }
        for name in names where name.hasPrefix("oj-tests-shared-") {
            let suffix = name.dropFirst("oj-tests-shared-".count)
            guard UUID(uuidString: String(suffix)) != nil else { continue }
            let url = temp.appendingPathComponent(name)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
            if now.timeIntervalSince(modified) >= age { try? fm.removeItem(at: url) }
        }
    }

    nonisolated static func processIsAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// `oj-tests-shared-<uid>-<FNV-1a of this checkout's path>`: stable across runs.
    static func directoryName(checkout: String = #filePath, uid: uid_t = getuid()) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in URL(fileURLWithPath: checkout).deletingLastPathComponent().path.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return "oj-tests-shared-\(uid)-\(String(hash, radix: 16))"
    }

    /// Points the test-mode env vars at the run-wide directory (keeps every
    /// `.shared` singleton off the real journal and real Keychain).
    static func pin() {
        setenv("OMEGA_JOURNAL_TEST_DATABASE_PATH", root.appendingPathComponent("shared.sqlite3").path, 1)
        setenv("OMEGA_JOURNAL_TEST_ATTACHMENTS_PATH", root.appendingPathComponent("shared-att", isDirectory: true).path, 1)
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
                // Past the deadline only because this task didn't get to run? Let
                // queued work go first, then decide.
                await Task.yield()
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
