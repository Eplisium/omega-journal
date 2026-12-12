import Foundation
import Testing
@testable import OmegaJournal

/// The shared test helpers themselves (TestSharedEnvironment.swift).
@Suite("Test helpers: shared environment, waits and clock")
@MainActor
struct W2EngTestHygieneTests {
    @Test("legacy per-run UUID folders are swept once they are a day old")
    func legacyRootsSwept() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("oj-w2eng-legacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: temp) }
        let old = "oj-tests-shared-\(UUID().uuidString)"
        let young = "oj-tests-shared-\(UUID().uuidString)"
        for name in [old, young, "oj-tests-shared-501-abc", "unrelated",
                     "oj-test-runner-unpinned-501/run-999999", "oj-test-runner-unpinned-502/run-\(getpid())"] {
            try fm.createDirectory(at: temp.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let now = Date()
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-2 * 86_400)], ofItemAtPath: temp.appendingPathComponent(old).path)
        TestSharedEnvironment.removeLegacyRoots(in: temp, now: now)
        // The old unpinned parent goes once its last run is finished; a live run keeps it.
        #expect(Set(try fm.contentsOfDirectory(atPath: temp.path))
                == [young, "oj-tests-shared-501-abc", "unrelated", "oj-test-runner-unpinned-502"])
    }

    @Test("TestWait.until returns as soon as the condition holds, and false on timeout")
    func waitUntil() async {
        #expect(await TestWait.until { true })
        var polls = 0
        #expect(await TestWait.until(timeout: .seconds(30)) { polls += 1; return polls >= 3 })
        #expect(polls == 3, "stops polling once the condition holds")
        #expect(await TestWait.until(timeout: .milliseconds(50)) { false } == false)
    }

    @Test("TestWait.settled ends when a task finishes or is cancelled")
    func settled() async {
        #expect(await TestWait.settled(nil))
        let sleeper = Task<Void, Never>.detached { try? await Task.sleep(for: .seconds(60)) }
        sleeper.cancel()
        #expect(await TestWait.settled(sleeper, timeout: .seconds(30)))
        let stuck = Task<Void, Never>.detached { try? await Task.sleep(for: .seconds(60)) }
        defer { stuck.cancel() }
        #expect(await TestWait.settled(stuck, timeout: .milliseconds(50)) == false)
    }

    @Test("TestClock measures time to local midnight with an injected date")
    func midnight() async throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let late = try #require(cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 23, minute: 59, second: 50)))
        #expect(TestClock.secondsUntilMidnight(from: late, calendar: cal) == 10)
        let noon = try #require(cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 12)))
        #expect(TestClock.secondsUntilMidnight(from: noon, calendar: cal) == 12 * 3600)
        // DST: 2026-11-01 is 25 hours long in New York.
        let dstStart = try #require(cal.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 0)))
        #expect(TestClock.secondsUntilMidnight(from: dstStart, calendar: cal) == 25 * 3600)
        // Far from midnight: returns without sleeping (a sleep here would be 12 h).
        await TestClock.awayFromMidnight(calendar: cal, now: { noon })
        TestClock.holdAwayFromMidnight(calendar: cal, now: { noon })
    }
}
