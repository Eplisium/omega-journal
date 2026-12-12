import Foundation
import Testing

extension Tag {
    /// File/bash/git checks of the packaging scripts, CI and repo layout.
    @Tag static var tooling: Self
}

extension Trait where Self == ConditionTrait {
    /// Tooling suites prove nothing under the Thread Sanitizer (no app threads,
    /// just subprocesses), so the TSan CI job (TSAN_OPTIONS set) skips them.
    static var skippedUnderThreadSanitizer: Self {
        .disabled(if: ProcessInfo.processInfo.environment["TSAN_OPTIONS"] != nil,
                  "tooling checks are not thread checks")
    }
}
