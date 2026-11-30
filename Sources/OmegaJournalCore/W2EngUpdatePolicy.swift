import Foundation

// MARK: - Update checks for the direct (DMG) channel (wave 2, eng)
//
// Pure logic behind `W2EngUpdateChecker` (app target): parsing the GitHub
// Releases API answer, comparing versions, deciding when a check is due and
// which links are safe to open. No networking here, so every rule is unit
// tested without a network (`W2EngUpdatePolicyTests`).
//
// The App Store build never checks: the App Store updates it. The checker
// enforces that; this file only knows about versions and releases.

/// A semantic version (`MAJOR.MINOR.PATCH[-PRERELEASE][+BUILD]`, semver 2.0
/// precedence). Accepts a leading `v` (`v1.2.0`, the tag style used on
/// GitHub) and a missing patch or minor (`1.3` == `1.3.0`).
public struct W2EngSemanticVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    /// Dot-separated pre-release identifiers (`beta.2` → `["beta", "2"]`); empty for a release.
    public let prerelease: [String]

    public init(major: Int, minor: Int, patch: Int, prerelease: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    public init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first == "v" || text.first == "V" { text.removeFirst() }
        // Build metadata never affects precedence.
        if let plus = text.firstIndex(of: "+") { text = String(text[..<plus]) }
        var pre: [String] = []
        if let dash = text.firstIndex(of: "-") {
            let tail = text[text.index(after: dash)...]
            pre = tail.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !pre.isEmpty, pre.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } })
            else { return nil }
            text = String(text[..<dash])
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber), let n = Int(part) else { return nil }
            numbers.append(n)
        }
        while numbers.count < 3 { numbers.append(0) }
        self.init(major: numbers[0], minor: numbers[1], patch: numbers[2], prerelease: pre)
    }

    public var isPrerelease: Bool { !prerelease.isEmpty }

    public var description: String {
        let core = "\(major).\(minor).\(patch)"
        return prerelease.isEmpty ? core : core + "-" + prerelease.joined(separator: ".")
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        // A pre-release sorts before the release it leads to.
        switch (lhs.prerelease.isEmpty, rhs.prerelease.isEmpty) {
        case (true, true), (true, false): return false
        case (false, true): return true
        case (false, false): break
        }
        for (a, b) in zip(lhs.prerelease, rhs.prerelease) where a != b {
            switch (Int(a), Int(b)) {
            case let (x?, y?): return x < y
            case (.some, nil): return true      // numeric identifiers sort first
            case (nil, .some): return false
            case (nil, nil): return a < b
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }
}

/// The parts of a GitHub release the update prompt needs.
public struct W2EngReleaseInfo: Equatable, Sendable {
    public let version: W2EngSemanticVersion
    public let tagName: String
    public let name: String
    /// Release notes as published (Markdown).
    public let notes: String
    /// The release page (`html_url`).
    public let pageURL: URL
    /// The `.dmg` asset, when the release has one on a trusted host.
    public let downloadURL: URL?
    public let publishedAt: Date?
    public let isPrerelease: Bool
    public let isDraft: Bool

    public init(version: W2EngSemanticVersion, tagName: String, name: String, notes: String, pageURL: URL,
                downloadURL: URL?, publishedAt: Date?, isPrerelease: Bool, isDraft: Bool) {
        self.version = version
        self.tagName = tagName
        self.name = name
        self.notes = notes
        self.pageURL = pageURL
        self.downloadURL = downloadURL
        self.publishedAt = publishedAt
        self.isPrerelease = isPrerelease
        self.isDraft = isDraft
    }

    /// Where Download goes: the DMG when there is one, else the release page.
    public var bestDownloadURL: URL { downloadURL ?? pageURL }
}

/// What a finished check means for the user.
public enum W2EngUpdateDecision: Equatable, Sendable {
    /// The release is newer than this copy.
    case available(W2EngReleaseInfo)
    /// Newer, but the user chose "Skip This Version" for exactly this version.
    case skipped(W2EngReleaseInfo)
    /// This copy is the latest release (or newer, e.g. a build from `main`).
    case upToDate(latest: W2EngSemanticVersion)
    /// This copy has no readable version (a raw `swift build` binary).
    case unknownCurrentVersion
}

public enum W2EngUpdateParseError: Error, Equatable, Sendable {
    case notJSON
    case missingField(String)
    case badVersion(String)
    case untrustedPage
}

public enum W2EngUpdatePolicy {
    /// Owner/repo of the public releases.
    public static let repository = "Eplisium/omega-journal"
    /// GitHub's "latest release" endpoint: the newest release that is neither
    /// a draft nor a pre-release.
    public static let latestReleaseAPI = URL(string: "https://api.github.com/repos/Eplisium/omega-journal/releases/latest")!
    /// Fallback page when an answer can't be used.
    public static let releasesPage = URL(string: "https://github.com/Eplisium/omega-journal/releases/latest")!
    /// Automatic checks run at most this often.
    public static let checkInterval: TimeInterval = 24 * 60 * 60

    /// True when an automatic check should run now. A last-check time in the
    /// future (clock moved back) counts as due, so a wrong clock can't stop
    /// checks for good.
    public static func isCheckDue(lastCheck: Date?, now: Date, interval: TimeInterval = checkInterval) -> Bool {
        guard let lastCheck else { return true }
        if lastCheck > now { return true }
        return now.timeIntervalSince(lastCheck) >= interval
    }

    /// Compares this copy's `CFBundleShortVersionString` with a release.
    /// Drafts and pre-releases are never offered.
    public static func decision(currentVersion: String?, release: W2EngReleaseInfo, skippedVersion: String?) -> W2EngUpdateDecision {
        guard let raw = currentVersion, let current = W2EngSemanticVersion(raw) else { return .unknownCurrentVersion }
        guard !release.isDraft, !release.isPrerelease, !release.version.isPrerelease, release.version > current else {
            return .upToDate(latest: release.version)
        }
        if let skippedVersion, W2EngSemanticVersion(skippedVersion) == release.version {
            return .skipped(release)
        }
        return .available(release)
    }

    /// Only GitHub pages and GitHub-hosted release assets are opened from an
    /// API answer, over HTTPS. Anything else falls back to `releasesPage`.
    public static func isTrustedURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        let trusted = ["github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"]
        return trusted.contains(host)
    }

    /// Parses `GET /repos/{owner}/{repo}/releases/latest`.
    public static func parseLatestRelease(_ data: Data) throws -> W2EngReleaseInfo {
        guard let object = try? JSONSerialization.jsonObject(with: data), let json = object as? [String: Any] else {
            throw W2EngUpdateParseError.notJSON
        }
        guard let tag = json["tag_name"] as? String, !tag.isEmpty else { throw W2EngUpdateParseError.missingField("tag_name") }
        guard let version = W2EngSemanticVersion(tag) else { throw W2EngUpdateParseError.badVersion(tag) }
        guard let pageText = json["html_url"] as? String, let page = URL(string: pageText) else {
            throw W2EngUpdateParseError.missingField("html_url")
        }
        guard isTrustedURL(page) else { throw W2EngUpdateParseError.untrustedPage }
        let assets = (json["assets"] as? [[String: Any]]) ?? []
        let dmg = preferredDMG(in: assets, version: version)
        return W2EngReleaseInfo(
            version: version,
            tagName: tag,
            name: (json["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Omega Journal \(version)",
            notes: (json["body"] as? String) ?? "",
            pageURL: page,
            downloadURL: dmg,
            publishedAt: (json["published_at"] as? String).flatMap(parseDate),
            isPrerelease: (json["prerelease"] as? Bool) ?? false,
            isDraft: (json["draft"] as? Bool) ?? false)
    }

    /// The release's DMG: `Omega-Journal-<version>.dmg` when present, else the
    /// first `.dmg`. Checksums (`.dmg.sha256`) and untrusted hosts are ignored.
    static func preferredDMG(in assets: [[String: Any]], version: W2EngSemanticVersion) -> URL? {
        let candidates: [(name: String, url: URL)] = assets.compactMap { asset in
            guard let name = asset["name"] as? String, name.lowercased().hasSuffix(".dmg"),
                  let text = asset["browser_download_url"] as? String, let url = URL(string: text),
                  isTrustedURL(url) else { return nil }
            return (name, url)
        }
        let exact = "Omega-Journal-\(version).dmg".lowercased()
        return (candidates.first { $0.name.lowercased() == exact } ?? candidates.first)?.url
    }

    static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    /// Release notes as short plain text for an alert: Markdown markers and
    /// links are reduced to their text, blank-line runs collapsed, and the
    /// result cut at `limit` characters on a line break when possible.
    public static func plainNotes(_ markdown: String, limit: Int = 1_200) -> String {
        var lines: [String] = []
        var previousBlank = true
        for raw in markdown.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("<!--") || line.hasPrefix("```") { continue }
            while line.hasPrefix("#") { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") { line = "• " + line.dropFirst(2) }
            line = stripInlineMarkdown(line)
            if line.isEmpty {
                if !previousBlank { lines.append("") }
                previousBlank = true
            } else {
                lines.append(line)
                previousBlank = false
            }
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        let text = lines.joined(separator: "\n")
        guard text.count > limit, limit > 1 else { return text }
        let cut = text.prefix(limit)
        if let lastBreak = cut.lastIndex(of: "\n"), cut.distance(from: cut.startIndex, to: lastBreak) > limit / 2 {
            return String(cut[..<lastBreak]) + "\n…"
        }
        return String(cut) + "…"
    }

    /// `[text](url)` → `text`, and `**`, `__`, `` ` `` markers removed.
    static func stripInlineMarkdown(_ line: String) -> String {
        var out = ""
        var index = line.startIndex
        while index < line.endIndex {
            let ch = line[index]
            if ch == "[", let close = line[index...].firstIndex(of: "]"),
               line.index(after: close) < line.endIndex, line[line.index(after: close)] == "(",
               let paren = line[close...].firstIndex(of: ")") {
                out += line[line.index(after: index)..<close]
                index = line.index(after: paren)
                continue
            }
            out.append(ch)
            index = line.index(after: index)
        }
        for marker in ["**", "__", "`"] { out = out.replacingOccurrences(of: marker, with: "") }
        return out
    }
}
