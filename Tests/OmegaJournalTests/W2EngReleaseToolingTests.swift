import Foundation
import Testing

/// Release tooling and repo hygiene (wave 2, eng): the release preflight runs
/// against a throwaway git repo with a stub `gh`, the cask template renders,
/// dSYMs are archived by both release pipelines, and the repo ships no cruft.
@Suite("Release preflight, cask bump and repo hygiene", .serialized)
struct W2EngReleaseToolingTests {
    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func read(_ path: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(path), encoding: .utf8)
    }

    struct Result { let status: Int32; let output: String }

    /// Throwaway $HOME for child processes.
    static let scratchHome: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("oj-w2eng-home-\(getpid())", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// Runs a command with a clean, deterministic environment.
    @discardableResult
    static func run(_ args: [String], in dir: URL, env extra: [String: String] = [:]) throws -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = args
        p.currentDirectoryURL = dir
        var env = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            // Never the checkout: tools write caches under $HOME/Library.
            "HOME": scratchHome.path,
            "PYTHONDONTWRITEBYTECODE": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.invalid",
            "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.invalid",
            "TMPDIR": FileManager.default.temporaryDirectory.path,
        ]
        env.merge(extra) { _, new in new }
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Result(status: p.terminationStatus, output: String(bytes: data, encoding: .utf8) ?? "<non-UTF-8 output>")
    }

    /// A clone of a bare "origin" on `main` with VERSION 1.3.0, pushed; plus a
    /// stub `gh` that prints `$GH_STUB_RUNS` (one "status conclusion" per line).
    static func makeRepo() throws -> (root: URL, clone: URL, bin: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("oj-w2eng-preflight-\(UUID().uuidString)", isDirectory: true)
        let origin = root.appendingPathComponent("origin.git")
        let clone = root.appendingPathComponent("clone")
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try run(["git", "init", "-q", "--bare", "-b", "main", origin.path], in: root)
        try run(["git", "init", "-q", "-b", "main", clone.path], in: root)
        try "1.3.0\n".write(to: clone.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
        try run(["git", "add", "VERSION"], in: clone)
        try run(["git", "commit", "-q", "-m", "init"], in: clone)
        try run(["git", "remote", "add", "origin", origin.path], in: clone)
        let push = try run(["git", "push", "-q", "-u", "origin", "main"], in: clone)
        #expect(push.status == 0, "\(push.output)")
        let gh = bin.appendingPathComponent("gh")
        try "#!/bin/sh\nprintf '%s' \"$GH_STUB_RUNS\"\n[ -n \"$GH_STUB_RUNS\" ] && printf '\\n'\nexit \"${GH_STUB_STATUS:-0}\"\n"
            .write(to: gh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
        return (root, clone, bin)
    }

    static func preflight(_ clone: URL, bin: URL, version: String = "1.3.0", env: [String: String] = [:]) throws -> Result {
        let libs = repoRoot.appendingPathComponent("scripts/lib")
        let script = """
        set -euo pipefail
        OJ_PROJECT_DIR="\(clone.path)"
        source "\(libs.path)/oj-packaging.sh"
        source "\(libs.path)/oj-release.sh"
        oj_release_preflight "\(version)"
        """
        var merged = ["PATH": "\(bin.path):/usr/bin:/bin:/usr/sbin:/sbin", "GH_STUB_RUNS": "completed success"]
        merged.merge(env) { _, new in new }
        return try run(["bash", "-c", script], in: clone, env: merged)
    }

    @Test("preflight passes for a clean, pushed main with green CI and a new tag")
    func preflightPasses() throws {
        let (root, clone, bin) = try Self.makeRepo()
        defer { try? FileManager.default.removeItem(at: root) }
        let result = try Self.preflight(clone, bin: bin)
        #expect(result.status == 0, "\(result.output)")
        #expect(result.output.contains("Preflight OK"))
        // A later run that also failed doesn't hide the green one for the same commit.
        let mixed = try Self.preflight(clone, bin: bin, env: ["GH_STUB_RUNS": "completed failure\ncompleted success"])
        #expect(mixed.status == 0, "\(mixed.output)")
    }

    @Test("preflight lists every problem and stops")
    func preflightFailures() throws {
        let (root, clone, bin) = try Self.makeRepo()
        defer { try? FileManager.default.removeItem(at: root) }

        let wrongVersion = try Self.preflight(clone, bin: bin, version: "1.4.0")
        #expect(wrongVersion.status != 0)
        #expect(wrongVersion.output.contains("VERSION says '1.3.0', expected '1.4.0'"))

        for (runs, needle) in [("completed failure", "did not pass"), ("in_progress ", "still running"), ("", "no ci.yml run")] {
            let ci = try Self.preflight(clone, bin: bin, env: ["GH_STUB_RUNS": runs])
            #expect(ci.status != 0, "CI '\(runs)'")
            #expect(ci.output.contains(needle), "CI '\(runs)': \(ci.output)")
        }
        let ghBroken = try Self.preflight(clone, bin: bin, env: ["GH_STUB_STATUS": "1"])
        #expect(ghBroken.status != 0)
        #expect(ghBroken.output.contains("gh run list failed"))

        try "x".write(to: clone.appendingPathComponent("stray.txt"), atomically: true, encoding: .utf8)
        let dirty = try Self.preflight(clone, bin: bin)
        #expect(dirty.status != 0)
        #expect(dirty.output.contains("working tree is not clean"))
        #expect(dirty.output.contains("stray.txt"))
        try FileManager.default.removeItem(at: clone.appendingPathComponent("stray.txt"))

        try Self.run(["git", "commit", "-q", "--allow-empty", "-m", "local only"], in: clone)
        let unpushed = try Self.preflight(clone, bin: bin)
        #expect(unpushed.status != 0)
        #expect(unpushed.output.contains("is not origin/main"))
        try Self.run(["git", "push", "-q", "origin", "main"], in: clone)

        try Self.run(["git", "tag", "v1.3.0"], in: clone)
        let tagged = try Self.preflight(clone, bin: bin)
        #expect(tagged.status != 0)
        #expect(tagged.output.contains("tag v1.3.0 already exists locally"))
        try Self.run(["git", "push", "-q", "origin", "v1.3.0"], in: clone)
        try Self.run(["git", "tag", "-d", "v1.3.0"], in: clone)
        let remoteTag = try Self.preflight(clone, bin: bin)
        #expect(remoteTag.output.contains("already exists on origin"), "\(remoteTag.output)")
        try Self.run(["git", "push", "-q", "origin", ":refs/tags/v1.3.0"], in: clone)
        try Self.run(["git", "tag", "-d", "v1.3.0"], in: clone)

        try Self.run(["git", "checkout", "-q", "-b", "feature"], in: clone)
        let branch = try Self.preflight(clone, bin: bin)
        #expect(branch.status != 0)
        #expect(branch.output.contains("on branch feature"))

        let skipped = try Self.preflight(clone, bin: bin, env: ["OMEGA_JOURNAL_SKIP_PREFLIGHT": "1"])
        #expect(skipped.status == 0)
        #expect(skipped.output.contains("do not publish"))
    }

    @Test("the cask bump renders the tap's cask with the new version and checksum")
    func caskBump() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oj-w2eng-cask-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let sha = String(repeating: "0123456789abcdef", count: 4)
        try "\(sha)  Omega-Journal-1.3.0.dmg\n".write(to: dir.appendingPathComponent("Omega-Journal-1.3.0.dmg.sha256"),
                                                   atomically: true, encoding: .utf8)
        let result = try Self.run(["bash", Self.repoRoot.appendingPathComponent("scripts/make_cask_bump.sh").path, "1.3.0"],
                                  in: dir, env: ["OMEGA_JOURNAL_DIST_DIR": dir.path])
        #expect(result.status == 0, "\(result.output)")
        #expect(result.output.contains("version \"1.3.0\""))
        let cask = try String(contentsOf: dir.appendingPathComponent("homebrew/omega-journal.rb"), encoding: .utf8)
        #expect(cask.contains("version \"1.3.0\"\n  sha256 \"\(sha)\""))
        #expect(cask.contains("depends_on macos: :sonoma"))
        #expect(cask.contains("strategy :github_latest"))
        #expect(cask.contains("releases/download/v#{version}/Omega-Journal-#{version}.dmg"))
        #expect(!cask.contains("@"), "unreplaced placeholder")

        let bad = try Self.run(["bash", Self.repoRoot.appendingPathComponent("scripts/make_cask_bump.sh").path, "1.3.0", "/nonexistent"],
                               in: dir, env: ["OMEGA_JOURNAL_DIST_DIR": dir.appendingPathComponent("empty").path])
        #expect(bad.status != 0)
    }

    @Test("both release pipelines run the preflight/dSYM steps")
    func pipelinesWired() throws {
        let release = try Self.read("scripts/make_release.sh")
        #expect(release.contains("oj_release_preflight \"$VERSION\""))
        #expect(release.contains("oj_archive_dsyms \"$DIST/Omega-Journal-$VERSION.dSYM.zip\" \"$OJ_BINARY\" \"$OJ_WIDGET_BINARY\""))
        #expect(release.contains("scripts/make_cask_bump.sh"))
        let mas = try Self.read("scripts/make_mas.sh")
        #expect(mas.contains("oj_archive_dsyms \"$DIST/OmegaJournal-$VERSION-$BUILD_NUMBER.dSYM.zip\""))
        let lib = try Self.read("scripts/lib/oj-release.sh")
        #expect(lib.contains("dwarfdump --uuid"), "dSYM UUIDs are checked against the binary")
    }

    @Test("CI pins every action to a commit SHA and lints the release scripts")
    func ciHardening() throws {
        let ci = try Self.read(".github/workflows/ci.yml")
        let uses = ci.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("- uses:") || $0.hasPrefix("uses:") }
        #expect(!uses.isEmpty)
        for line in uses {
            let ref = line.split(separator: "@").last.map { String($0.split(separator: " ").first ?? "") } ?? ""
            #expect(ref.count == 40 && ref.allSatisfy(\.isHexDigit), "not pinned to a SHA: \(line)")
            #expect(line.contains("# v"), "pinned action needs its tag as a comment: \(line)")
        }
        #expect(ci.contains("shellcheck -x"))
        #expect(ci.contains("shellcheck -x build_app.sh scripts/*.sh scripts/lib/*.sh"), "release scripts are ShellChecked")
        #expect(ci.contains("--sanitize=thread"))
        #expect(ci.contains("swiftlint-baseline.json"))
        #expect(ci.contains("check_deployment_target.sh"))
    }

    @Test("bundles say MIT, not 'All rights reserved'")
    func copyright() throws {
        for path in ["packaging/Info.plist.template", "packaging/Widgets-Info.plist.template"] {
            let plist = try Self.read(path)
            #expect(!plist.contains("All rights reserved"), "\(path)")
            #expect(plist.contains("Copyright © @YEAR@ Zach Gladfelter. MIT License."), "\(path)")
        }
        #expect(try Self.read("LICENSE").hasPrefix("MIT License"))
    }

    @Test(".gitignore covers build output and release artifacts; no agent cruft is tracked")
    func repoHygiene() throws {
        let ignore = try Self.read(".gitignore").split(separator: "\n").map(String.init)
        for pattern in [".build/", "dist/", "*.dSYM/", "*.dSYM.zip"] {
            #expect(ignore.contains(pattern), "missing \(pattern)")
        }
        let tracked = try Self.run(["git", "ls-files"], in: Self.repoRoot)
        guard tracked.status == 0 else { return }   // not a git checkout (source tarball)
        let files = Set(tracked.output.split(separator: "\n").map(String.init))
        for cruft in [".hermes-task-common.md", ".windop/config.json", ".windop/tasks/tasks.json"] {
            #expect(!files.contains(cruft), "\(cruft) is tracked")
        }
        #expect(!files.contains { $0.hasPrefix("dist/") || $0.hasSuffix(".dSYM.zip") || $0.hasSuffix(".log") })
        // Agent plans and notes can quote real journal text (.hermes/ is ignored for that reason).
        #expect(!files.contains { $0.hasPrefix(".hermes/") || $0.hasPrefix(".windop/") }, "agent state is tracked")
    }

    @Test("migration fixtures are up to date with their generator")
    func fixturesCurrent() throws {
        let result = try Self.run(["python3", "scripts/make_migration_fixtures.py", "--check"], in: Self.repoRoot)
        #expect(result.status == 0, "\(result.output)")
    }
}
