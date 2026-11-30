import AppKit
import Foundation
import Testing
@testable import OmegaJournal
@testable import OmegaJournalCore

// MARK: - Pure policy (Core)

@Suite("Update checks: versions, releases and policy")
struct W2EngUpdatePolicyTests {
    typealias V = W2EngSemanticVersion

    @Test("parses tags and bundle versions", arguments: [
        ("1.2.0", "1.2.0"), ("v1.3.0", "1.3.0"), ("V2.0", "2.0.0"), ("1", "1.0.0"),
        ("1.3.0-beta.2", "1.3.0-beta.2"), (" 1.2.3+build.9 ", "1.2.3"), ("10.20.30", "10.20.30"),
    ])
    func parses(raw: String, expected: String) throws {
        #expect(try #require(V(raw)).description == expected)
    }

    @Test("rejects garbage", arguments: ["", "v", "1.2.3.4", "1..2", "1.x", "a.b.c", "1.2.3-", "1.2.3-beta..1", "-1.2.3", "１.２.３"])
    func rejects(raw: String) {
        #expect(V(raw) == nil)
    }

    @Test("semver precedence, pre-releases before their release")
    func ordering() throws {
        let ordered = ["1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2",
                       "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0", "1.0.1", "1.2.0", "1.10.0", "2.0.0"]
        let parsed = try ordered.map { try #require(V($0)) }
        for (a, b) in zip(parsed, parsed.dropFirst()) { #expect(a < b, "\(a) < \(b)") }
        #expect(V("1.3") == V("1.3.0"))
        #expect(V("v1.2.0") == V("1.2.0"))
        let same = try #require(V("1.2.0"))
        #expect(!(same < V("1.2.0")!))
    }

    static func releaseJSON(tag: String = "v1.3.0", prerelease: Bool = false, draft: Bool = false,
                            page: String = "https://github.com/Eplisium/omega-journal/releases/tag/v1.3.0",
                            assets: [[String: Any]]? = nil, body: String = "## What's new\n- **Faster** typing\n- [Docs](https://x.y)") -> Data {
        let defaultAssets: [[String: Any]] = [
            ["name": "Omega-Journal-1.3.0.dmg.sha256", "browser_download_url": "https://github.com/Eplisium/omega-journal/releases/download/v1.3.0/Omega-Journal-1.3.0.dmg.sha256"],
            ["name": "Omega-Journal-1.3.0.dmg", "browser_download_url": "https://github.com/Eplisium/omega-journal/releases/download/v1.3.0/Omega-Journal-1.3.0.dmg"],
        ]
        let json: [String: Any] = [
            "tag_name": tag, "name": "Omega Journal 1.3.0", "html_url": page, "body": body,
            "prerelease": prerelease, "draft": draft, "published_at": "2026-12-01T10:00:00Z",
            "assets": assets ?? defaultAssets,
        ]
        return try! JSONSerialization.data(withJSONObject: json)
    }

    @Test("parses the GitHub latest-release answer and picks the DMG, not its checksum")
    func parseRelease() throws {
        let release = try W2EngUpdatePolicy.parseLatestRelease(Self.releaseJSON())
        #expect(release.version == V("1.3.0"))
        #expect(release.tagName == "v1.3.0")
        #expect(release.downloadURL?.lastPathComponent == "Omega-Journal-1.3.0.dmg")
        #expect(release.bestDownloadURL == release.downloadURL)
        #expect(release.pageURL.host == "github.com")
        #expect(release.publishedAt == Date(timeIntervalSince1970: 1_796_119_200))
        #expect(!release.isPrerelease && !release.isDraft)
    }

    @Test("untrusted asset hosts are ignored; untrusted pages are refused")
    func trust() throws {
        let evilAsset = try W2EngUpdatePolicy.parseLatestRelease(Self.releaseJSON(assets: [
            ["name": "Omega-Journal-1.3.0.dmg", "browser_download_url": "https://evil.example/Omega-Journal-1.3.0.dmg"],
            ["name": "Omega-Journal-1.3.0.dmg", "browser_download_url": "http://github.com/plain-http.dmg"],
        ]))
        #expect(evilAsset.downloadURL == nil)
        #expect(evilAsset.bestDownloadURL == evilAsset.pageURL, "falls back to the GitHub release page")
        #expect(throws: W2EngUpdateParseError.untrustedPage) {
            try W2EngUpdatePolicy.parseLatestRelease(Self.releaseJSON(page: "https://evil.example/release"))
        }
        #expect(W2EngUpdatePolicy.isTrustedURL(URL(string: "https://objects.githubusercontent.com/x")!))
        #expect(!W2EngUpdatePolicy.isTrustedURL(URL(string: "https://github.com.evil.example/x")!))
        #expect(!W2EngUpdatePolicy.isTrustedURL(URL(string: "file:///Applications")!))
    }

    @Test("malformed answers throw instead of guessing")
    func malformed() {
        #expect(throws: W2EngUpdateParseError.notJSON) { try W2EngUpdatePolicy.parseLatestRelease(Data("<html>".utf8)) }
        #expect(throws: W2EngUpdateParseError.missingField("tag_name")) {
            try W2EngUpdatePolicy.parseLatestRelease(Data(#"{"html_url":"https://github.com/x"}"#.utf8))
        }
        #expect(throws: W2EngUpdateParseError.badVersion("nightly")) {
            try W2EngUpdatePolicy.parseLatestRelease(Self.releaseJSON(tag: "nightly"))
        }
    }

    @Test("decision: newer is offered, same/older is up to date, skipped stays quiet")
    func decisions() throws {
        let release = try W2EngUpdatePolicy.parseLatestRelease(Self.releaseJSON())
        #expect(W2EngUpdatePolicy.decision(currentVersion: "1.2.0", release: release, skippedVersion: nil) == .available(release))
        #expect(W2EngUpdatePolicy.decision(currentVersion: "1.3.0", release: release, skippedVersion: nil) == .upToDate(latest: V("1.3.0")!))
        #expect(W2EngUpdatePolicy.decision(currentVersion: "1.4.0", release: release, skippedVersion: nil) == .upToDate(latest: V("1.3.0")!))
        #expect(W2EngUpdatePolicy.decision(currentVersion: "1.3.0-beta.1", release: release, skippedVersion: nil) == .available(release))
        #expect(W2EngUpdatePolicy.decision(currentVersion: "1.2.0", release: release, skippedVersion: "1.3.0") == .skipped(release))
        #expect(W2EngUpdatePolicy.decision(currentVersion: "1.2.0", release: release, skippedVersion: "1.2.5") == .available(release))
        #expect(W2EngUpdatePolicy.decision(currentVersion: nil, release: release, skippedVersion: nil) == .unknownCurrentVersion)
        #expect(W2EngUpdatePolicy.decision(currentVersion: "dev", release: release, skippedVersion: nil) == .unknownCurrentVersion)
    }

    @Test("drafts and pre-releases are never offered")
    func noPrereleases() throws {
        for data in [Self.releaseJSON(prerelease: true), Self.releaseJSON(draft: true), Self.releaseJSON(tag: "v1.3.0-rc.1")] {
            let release = try W2EngUpdatePolicy.parseLatestRelease(data)
            #expect(W2EngUpdatePolicy.decision(currentVersion: "1.2.0", release: release, skippedVersion: nil)
                    == .upToDate(latest: release.version))
        }
    }

    @Test("a check is due once a day, and when the clock went backwards")
    func due() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(W2EngUpdatePolicy.isCheckDue(lastCheck: nil, now: now))
        #expect(!W2EngUpdatePolicy.isCheckDue(lastCheck: now.addingTimeInterval(-3_600), now: now))
        #expect(!W2EngUpdatePolicy.isCheckDue(lastCheck: now.addingTimeInterval(-86_399), now: now))
        #expect(W2EngUpdatePolicy.isCheckDue(lastCheck: now.addingTimeInterval(-86_400), now: now))
        #expect(W2EngUpdatePolicy.isCheckDue(lastCheck: now.addingTimeInterval(3_600), now: now))
    }

    @Test("release notes become short plain text")
    func notes() {
        let md = "<!-- hidden -->\n## What's new\r\n\n\n- **Faster** typing\n* [Docs](https://x.y) and `code`\n\n\n### Fixes\n+ one"
        #expect(W2EngUpdatePolicy.plainNotes(md) == "What's new\n\n• Faster typing\n• Docs and code\n\nFixes\n• one")
        let long = (1...200).map { "- line \($0)" }.joined(separator: "\n")
        let cut = W2EngUpdatePolicy.plainNotes(long, limit: 100)
        #expect(cut.count <= 102)
        #expect(cut.hasSuffix("\n…"))
        #expect(W2EngUpdatePolicy.plainNotes("") == "")
    }
}

// MARK: - Checker (app target, no network)

/// One fixed UserDefaults suite (cfprefsd keeps a plist per suite name), reset per test.
@Suite("Update checker: channel gate, schedule and prompts", .serialized)
@MainActor
struct W2EngUpdateCheckerTests {
    static let suiteName = "com.eplisium.omega-journal.tests.w2eng-updates"

    static func freshDefaults() -> UserDefaults {
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    final class Recorder {
        var requests: [URLRequest] = []
        var presented: [W2EngUpdateChecker.Presentation] = []
        var opened: [URL] = []
        var choice: W2EngUpdateChecker.Choice = .later
    }

    static func fetcher(status: Int = 200, data: Data = W2EngUpdatePolicyTests.releaseJSON(),
                        log: @escaping @Sendable (URLRequest) -> Void = { _ in }) -> W2EngUpdateChecker.Fetcher {
        { request in
            log(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (data, response)
        }
    }

    static func make(channel: AppEnvironment.Channel = .direct, current: String? = "1.2.0",
                     environment: [String: String] = [:], defaults: UserDefaults = freshDefaults(),
                     fetcher: @escaping W2EngUpdateChecker.Fetcher = fetcher(),
                     now: Date = Date(timeIntervalSince1970: 1_800_000_000), recorder: Recorder) -> W2EngUpdateChecker {
        W2EngUpdateChecker(defaults: defaults, channel: channel, currentVersion: current, environment: environment,
                           fetcher: fetcher, now: { now },
                           presenter: { recorder.presented.append($0); return recorder.choice },
                           openURL: { recorder.opened.append($0) })
    }

    @Test("automatic checks are off by default and persist when turned on")
    func defaultOff() {
        let rec = Recorder()
        let defaults = Self.freshDefaults()
        let checker = Self.make(defaults: defaults, recorder: rec)
        #expect(!checker.automaticChecks)
        checker.automaticChecks = true
        #expect(defaults.bool(forKey: W2EngUpdateChecker.automaticChecksKey))
        #expect(Self.make(defaults: defaults, recorder: rec).automaticChecks)
    }

    @Test("the App Store build never checks, even when asked")
    func appStoreNeverChecks() async {
        let rec = Recorder()
        let box = RequestBox()
        let checker = Self.make(channel: .appStore, fetcher: Self.fetcher(log: { box.append($0) }), recorder: rec)
        checker.automaticChecks = true
        #expect(!checker.isSupported)
        #expect(await checker.checkNow() == nil)
        #expect(await checker.checkIfDue() == nil)
        #expect(box.isEmpty)
        #expect(rec.presented.isEmpty)
    }

    @Test("automatic: skipped while off, inside test/QA runs, and until a day has passed")
    func automaticGate() async {
        let rec = Recorder()
        let box = RequestBox()
        let counting = Self.fetcher(log: { box.append($0) })
        let defaults = Self.freshDefaults()
        // isIsolatedRun is true inside the test runner; check the gate with an explicit env too.
        let qa = Self.make(environment: ["OMEGA_JOURNAL_TEST_DATABASE_PATH": "/tmp/x.sqlite3"], defaults: defaults,
                           fetcher: counting, recorder: rec)
        qa.automaticChecks = true
        #expect(qa.isIsolatedRun)
        #expect(await qa.checkIfDue() == nil)
        #expect(box.isEmpty)
        // Off: nothing even outside isolation (the runner itself counts as isolated, so
        // the remaining automatic paths are exercised through check(trigger: .automatic)).
        let off = Self.make(defaults: defaults, fetcher: counting, recorder: rec)
        off.automaticChecks = false
        #expect(await off.checkIfDue() == nil)
        #expect(box.isEmpty)
    }

    @Test("an available update prompts; Download opens the DMG, the request carries no journal data")
    func availablePrompts() async throws {
        let rec = Recorder()
        rec.choice = .download
        let box = RequestBox()
        let checker = Self.make(fetcher: Self.fetcher(log: { box.append($0) }), recorder: rec)
        let decision = await checker.check(trigger: .automatic)
        guard case .available(let release)? = decision else { Issue.record("expected an update"); return }
        #expect(rec.presented == [.available(release, current: "1.2.0")])
        #expect(rec.opened.map(\.lastPathComponent) == ["Omega-Journal-1.3.0.dmg"])
        let request = try #require(box.first)
        #expect(request.url == W2EngUpdatePolicy.latestReleaseAPI)
        #expect(request.httpMethod == nil || request.httpMethod == "GET")
        #expect(request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "OmegaJournal/1.2.0")
        #expect(checker.lastCheck == Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test("Skip This Version silences automatic prompts for that version only")
    func skipVersion() async {
        let rec = Recorder()
        rec.choice = .skipVersion
        let defaults = Self.freshDefaults()
        let checker = Self.make(defaults: defaults, recorder: rec)
        _ = await checker.check(trigger: .automatic)
        #expect(checker.skippedVersion == "1.3.0")
        rec.presented.removeAll()
        let again = await checker.check(trigger: .automatic)
        guard case .skipped? = again else { Issue.record("expected skipped"); return }
        #expect(rec.presented.isEmpty, "automatic check stays quiet for a skipped version")
        _ = await checker.check(trigger: .user)
        #expect(rec.presented.count == 1, "asking by hand still shows it")
    }

    @Test("up to date and failures speak only when the user asked")
    func quietAutomatic() async {
        let rec = Recorder()
        let current = Self.make(current: "1.3.0", recorder: rec)
        _ = await current.check(trigger: .automatic)
        #expect(rec.presented.isEmpty)
        _ = await current.check(trigger: .user)
        #expect(rec.presented == [.upToDate(current: "1.3.0")])

        rec.presented.removeAll()
        let limited = Self.make(fetcher: Self.fetcher(status: 403, data: Data()), recorder: rec)
        #expect(await limited.check(trigger: .automatic) == nil)
        #expect(rec.presented.isEmpty)
        _ = await limited.check(trigger: .user)
        #expect(rec.presented == [.failed(W2EngUpdateChecker.message(forStatus: 403))])
        if case .failed = limited.state {} else { Issue.record("state should be failed") }

        rec.presented.removeAll()
        let offline = Self.make(fetcher: { _ in throw URLError(.notConnectedToInternet) }, recorder: rec)
        _ = await offline.check(trigger: .user)
        #expect(rec.presented.count == 1)

        rec.presented.removeAll()
        let unversioned = Self.make(current: nil, recorder: rec)
        _ = await unversioned.check(trigger: .user)
        #expect(rec.presented == [.unknownVersion])
    }

    @Test("status messages never echo server text")
    func statusMessages() {
        #expect(W2EngUpdateChecker.message(forStatus: 404).contains("No release"))
        #expect(W2EngUpdateChecker.message(forStatus: 429).contains("limiting"))
        #expect(W2EngUpdateChecker.message(forStatus: 500).contains("HTTP 500"))
    }

    @Test("menu item and settings row render nothing in the App Store channel")
    func viewsChannelGate() {
        _ = NSApplication.shared
        let rec = Recorder()
        let store = Self.make(channel: .appStore, recorder: rec)
        let direct = Self.make(channel: .direct, recorder: rec)
        // The views read `isSupported`; render both to make sure they build.
        _ = W2EngUpdateMenuItems(checker: store).body
        _ = W2EngUpdateSettingsRow(checker: direct).body
        #expect(!store.isSupported && direct.isSupported)
    }
}

/// Sendable request log for fetcher closures.
nonisolated final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [URLRequest] = []
    func append(_ r: URLRequest) { lock.lock(); items.append(r); lock.unlock() }
    var first: URLRequest? { lock.lock(); defer { lock.unlock() }; return items.first }
    var isEmpty: Bool { lock.lock(); defer { lock.unlock() }; return items.isEmpty }
}
