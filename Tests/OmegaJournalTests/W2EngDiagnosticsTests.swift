import Foundation
import Testing
@testable import OmegaJournal

@Suite("Local diagnostics: MetricKit payload store and signposts")
@MainActor
struct W2EngDiagnosticsTests {
    static func tempStore() -> W2EngDiagnosticsStore {
        W2EngDiagnosticsStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("oj-w2eng-diag-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Diagnostics", isDirectory: true))
    }

    @Test("payloads are saved privately (0700 folder, 0600 files) with sortable names")
    func savesPrivately() throws {
        let store = Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        let date = Date(timeIntervalSince1970: 1_796_119_200)   // 2026-12-01 10:00:00 UTC
        let url = try store.save(Data(#"{"hang":1}"#.utf8), kind: "Hang/../x", at: date)
        #expect(url.deletingLastPathComponent().standardizedFileURL == store.directory.standardizedFileURL)
        #expect(url.lastPathComponent.hasPrefix("hang----x-20261201-100000-"))
        #expect(url.pathExtension == "json")
        let fm = FileManager.default
        let dirMode = try #require(try fm.attributesOfItem(atPath: store.directory.path)[.posixPermissions] as? NSNumber)
        let fileMode = try #require(try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
        #expect(dirMode.intValue & 0o777 == 0o700)
        #expect(fileMode.intValue & 0o777 == 0o600)
        #expect(try Data(contentsOf: url) == Data(#"{"hang":1}"#.utf8))
    }

    @Test("only the newest payloads are kept")
    func prunes() throws {
        let store = Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        let base = Date(timeIntervalSince1970: 1_796_119_200)
        var urls: [URL] = []
        for i in 0..<7 {
            let url = try store.save(Data("{}".utf8), kind: "metrics", at: base.addingTimeInterval(Double(i)), keep: 100)
            // Distinct modification times, oldest first.
            try FileManager.default.setAttributes([.modificationDate: base.addingTimeInterval(Double(i))], ofItemAtPath: url.path)
            urls.append(url)
        }
        store.prune(keeping: 3)
        let left = store.files()
        #expect(left.count == 3)
        #expect(Set(left.map(\.lastPathComponent)) == Set(urls.suffix(3).map(\.lastPathComponent)))
        #expect(left.first?.lastPathComponent == urls.last?.lastPathComponent, "newest first")
    }

    @Test("an empty or missing folder lists nothing and pruning is harmless")
    func emptyFolder() {
        let store = Self.tempStore()
        #expect(store.files().isEmpty)
        store.prune(keeping: 0)
        #expect(!FileManager.default.fileExists(atPath: store.directory.path))
    }

    @Test("test and QA runs write next to the temp journal, never to Application Support")
    func defaultDirectory() {
        let qa = W2EngDiagnosticsStore.defaultDirectory(environment: ["OMEGA_JOURNAL_TEST_DATABASE_PATH": "/tmp/oj-qa/omega_journal.sqlite3"])
        #expect(qa.path == "/tmp/oj-qa/Diagnostics")
        let real = W2EngDiagnosticsStore.defaultDirectory(environment: [:])
        #expect(real.path.hasSuffix("/OmegaJournal/Diagnostics"))
        #expect(real.path.contains("Application Support"))
    }

    @Test("record() files a payload and never throws; start() is a no-op under the test runner")
    func recordAndStart() throws {
        let store = Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        let diagnostics = W2EngDiagnostics(store: store)
        diagnostics.record(Data(#"{"crash":true}"#.utf8), kind: "crash")
        #expect(store.files().count == 1)
        diagnostics.start()
        #expect(!diagnostics.isStarted, "the test runner never subscribes to MetricKit")

        // A folder that can't be created (a file is in the way) is logged, not raised.
        let blocked = Self.tempStore()
        try FileManager.default.createDirectory(at: blocked.directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: blocked.directory)
        defer { try? FileManager.default.removeItem(at: blocked.directory.deletingLastPathComponent()) }
        W2EngDiagnostics(store: blocked).record(Data("{}".utf8), kind: "metrics")
    }

    @Test("signpost intervals return their body's value (sync, async, throwing)")
    func signposts() async throws {
        #expect(OJSignpost.interval("test-sync") { 41 + 1 } == 42)
        let value = await OJSignpost.interval("test-async") { () async -> String in
            await Task.yield()
            return "done"
        }
        #expect(value == "done")
        struct Boom: Error {}
        #expect(throws: Boom.self) { try OJSignpost.interval("test-throw") { throw Boom() } }
        let state = OJSignpost.begin("test-span")
        OJSignpost.event("test-point")
        OJSignpost.end("test-span", state)
        // The launch interval opens once and closes once, however often it's called.
        OJLaunchSignpost.begin()
        OJLaunchSignpost.begin()
        let ended = OJLaunchSignpost.end()
        #expect(ended)
        #expect(OJLaunchSignpost.end() == false)
        OJLaunchSignpost.begin()
        #expect(OJLaunchSignpost.end() == false, "a second launch in one process is not a launch")
    }
}
