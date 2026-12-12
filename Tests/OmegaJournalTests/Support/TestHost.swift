import AppKit
import SwiftUI

/// Offscreen AppKit host for SwiftUI views under test.
///
/// Touches `NSApplication.shared` once (ThemeManager observes NSApp's
/// appearance; a nil NSApp crashes view construction), and settles layout by
/// looping until the view tree's frames stop changing instead of spinning the
/// main run loop for a fixed time. Each round still lets the run loop take one
/// short turn, because SwiftUI applies some state changes on the next pass.
@MainActor
enum TestHost {
    /// Call before building any view that reaches ThemeManager.
    static func prepare() { _ = NSApplication.shared }

    /// Lays out `hosting` in `window` until two consecutive rounds measure the
    /// same frames and `until` holds (at least `minimumRounds`, at most
    /// `maximumRounds` of about 10 ms each). Returns the final `until` value.
    @discardableResult
    static func settle(_ window: NSWindow, _ hosting: NSView,
                       minimumRounds: Int = 2, maximumRounds: Int = 8,
                       until condition: () -> Bool = { true }) -> Bool {
        var previous: [CGRect] = []
        var stable = 0
        for round in 0..<maximumRounds {
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            hosting.layoutSubtreeIfNeeded()
            let frames = frameSignature(of: hosting)
            stable = frames == previous ? stable + 1 : 0
            previous = frames
            if round + 1 >= minimumRounds, stable >= 1, condition() { return true }
        }
        return condition()
    }

    /// Async render turns for tests that assert something did NOT happen (no
    /// re-render, no rescan): a nested run loop inside a main-actor test never
    /// drains main-actor jobs (`.task`, debounce tasks), so each round
    /// suspends for real, then lays out. Positive waits use `TestWait.until`.
    static func drain(_ window: NSWindow, _ hosting: NSView? = nil,
                      rounds: Int = 3, every interval: Duration = .milliseconds(20)) async {
        for _ in 0..<rounds {
            try? await Task.sleep(for: interval)
            if let hosting {
                settle(window, hosting)
            } else {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
        }
    }

    /// Settles the window's content view.
    static func settle(_ window: NSWindow) {
        guard let content = window.contentView else { return }
        settle(window, content)
    }

    /// An offscreen borderless window hosting `view` at `size`.
    static func window<V: View>(_ view: V, size: CGSize) -> (NSWindow, NSHostingView<V>) {
        prepare()
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.frame = CGRect(origin: .zero, size: size)
        return (window, hosting)
    }

    private static func frameSignature(of view: NSView) -> [CGRect] {
        var out: [CGRect] = [view.frame]
        for sub in view.subviews { out += frameSignature(of: sub) }
        return out
    }
}
