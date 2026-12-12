import Foundation

/// The package checkout this test binary was built from, for the tests that
/// legitimately read repo files (packaging plists, release scripts, CI
/// config, a few wiring checks). "Never write X" bans are SwiftLint
/// custom rules (.swiftlint.yml), not source greps in tests.
nonisolated enum RepoFiles {
    /// The directory holding Package.swift, found by walking up from this file.
    static let root: URL = {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while dir.path != "/" {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) { return dir }
            dir = dir.deletingLastPathComponent()
        }
        fatalError("Package.swift not found above \(#filePath)")
    }()

    static func url(_ relative: String) -> URL { root.appendingPathComponent(relative) }

    static func read(_ relative: String) throws -> String {
        try String(contentsOf: url(relative), encoding: .utf8)
    }

    /// The body of the declaration starting at `signature`, from its opening
    /// brace to the matching closing brace (string literals and comments are
    /// not special-cased; fine for the wiring checks that use it).
    static func body(of signature: String, in source: String) -> String? {
        guard let start = source.range(of: signature),
              let open = source[start.upperBound...].firstIndex(of: "{") else { return nil }
        var depth = 0
        var index = open
        while index < source.endIndex {
            switch source[index] {
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return String(source[open...index]) }
            default: break
            }
            index = source.index(after: index)
        }
        return nil
    }
}
