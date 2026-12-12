import Foundation

// MARK: - Single-slot memo

/// Remembers ONE computed value and the key it was built for. Views keep it
/// in `@State` (the storage is a reference, so filling it inside `body` doesn't
/// trigger a re-render) to avoid rebuilding expensive derived data when only an
/// unrelated piece of state changed — e.g. the command palette rebuilt ~260
/// commands and re-ran body search on every ↑/↓ because the highlight index
/// lives in the same view.
///
/// A generic struct over a NON-generic box on purpose: Swift 6.3.3's optimizer
/// (Xcode 26.6) segfaults in EarlyPerfInliner on the deinit of a generic class
/// holding `Key?`/`Value?`, which broke the release build in CI.
struct SingleSlotMemo<Key: Equatable, Value> {
    private let box = SingleSlotMemoBox()

    init() {}

    /// How many times `build` ran (tests and perf checks).
    var builds: Int { box.builds }

    func value(for key: Key, build: () -> Value) -> Value {
        if let storedKey = box.key as? Key, storedKey == key, let value = box.value as? Value {
            return value
        }
        let fresh = build()
        box.builds += 1
        box.key = key
        box.value = fresh
        return fresh
    }

    func reset() {
        box.key = nil
        box.value = nil
    }
}

/// Type-erased storage for `SingleSlotMemo`.
final class SingleSlotMemoBox {
    var key: Any?
    var value: Any?
    var builds = 0
}
