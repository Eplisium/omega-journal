import Foundation
import Testing
@testable import OmegaJournal

/// The shared test helpers themselves (TestSharedEnvironment.swift).
@Suite("Test helpers: shared environment, waits and clock")
@MainActor
struct W2EngTestHygieneTests {
    @Test("the shared temp folder is fixed per user and checkout, so runs stop leaking one each")
    func sharedDirectoryIsStable() {
        let a = TestSharedEnvironment.directoryName(checkout: "/src/one/Tests/T/TestSharedEnvironment.swift", uid: 501)
        let b = TestSharedEnvironment.directoryName(checkout: "/src/one/Tests/T/TestSharedEnvironment.swift", uid: 501)
        let otherCheckout = TestSharedEnvironment.directoryName(checkout: "/src/two/Tests/T/TestSharedEnvironment.swift", uid: 501)
        let otherUser = TestSharedEnvironment.directoryName(checkout: "/src/one/Tests/T/TestSharedEnvironment.swift", uid: 502)
        #expect(a == b)
        #expect(a != otherCheckout)
        #expect(a != otherUser)
        #expect(a.hasPrefix("oj-tests-shared-501-"))
        #expect(!a.contains("-", after: "oj-tests-shared-501-"), "no UUID part")
        let root = TestSharedEnvironment.root
        #expect(root.lastPathComponent == "run-\(getpid())")
        #expect(root.deletingLastPathComponent().lastPathComponent == TestSharedEnvironment.directoryName())
    }

    @Test("finished runs' folders are removed; live runs' folders are kept")
    func staleRunsRemoved() throws {
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appendingPathComponent("oj-w2eng-stale-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: parent) }
        for name in ["run-111", "run-222", "run-\(getpid())", "oj-tests-shared-old", "run-abc"] {
            try fm.createDirectory(at: parent.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        TestSharedEnvironment.removeStaleRuns(in: parent) { $0 == 222 }
        let left = Set(try fm.contentsOfDirectory(atPath: parent.path))
        #expect(left == ["run-222", "run-\(getpid())"])
        #expect(TestSharedEnvironment.processIsAlive(getpid()))
    }

    @Test("legacy per-run UUID folders are swept once they are a day old")
    func legacyRootsSwept() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("oj-w2eng-legacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: temp) }
        let old = "oj-tests-shared-\(UUID().uuidString)"
        let young = "oj-tests-shared-\(UUID().uuidString)"
        for name in [old, young, "oj-tests-shared-501-abc", "unrelated"] {
            try fm.createDirectory(at: temp.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let now = Date()
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-2 * 86_400)], ofItemAtPath: temp.appendingPathComponent(old).path)
        TestSharedEnvironment.removeLegacyRoots(in: temp, now: now)
        #expect(Set(try fm.contentsOfDirectory(atPath: temp.path)) == [young, "oj-tests-shared-501-abc", "unrelated"])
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

private extension String {
    func contains(_ character: Character, after prefix: String) -> Bool {
        guard hasPrefix(prefix) else { return false }
        return dropFirst(prefix.count).contains(character)
    }
}
