import Foundation

// MARK: - Single-slot memo

/// Remembers ONE computed value and the key it was built for. Views keep it
/// in `@State` (a reference, so filling it inside `body` doesn't trigger a
/// re-render) to avoid rebuilding expensive derived data when only an
/// unrelated piece of state changed — e.g. the command palette rebuilt ~260
/// commands and re-ran body search on every ↑/↓ because the highlight index
/// lives in the same view.
final class W2BrowseMemo<Key: Equatable, Value> {
    private var key: Key?
    private var value: Value?
    /// How many times `build` ran (tests and perf checks).
    private(set) var builds = 0

    init() {}

    func value(for key: Key, build: () -> Value) -> Value {
        if let value, self.key == key { return value }
        let fresh = build()
        builds += 1
        self.key = key
        self.value = fresh
        return fresh
    }

    func reset() {
        key = nil
        value = nil
    }
}
