import AppKit
import SwiftUI

// MARK: - Sidebar material

/// The system sidebar material (vibrancy from behind the window) under a
/// theme tint, so the hand-drawn sidebar picks up the desktop like a native
/// `List(.sidebar)` while keeping each theme's colour. Reduce Transparency
/// (or Increase Contrast) gets the solid theme colour, as before.
struct W2BrowseSidebarBackground: View {
    let tint: Color

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    /// How much of the theme colour covers the material (1 = opaque).
    static func tintOpacity(reduceTransparency: Bool, increasedContrast: Bool) -> Double {
        reduceTransparency || increasedContrast ? 1 : 0.86
    }

    var body: some View {
        let opacity = Self.tintOpacity(reduceTransparency: reduceTransparency, increasedContrast: contrast == .increased)
        ZStack {
            if opacity < 1 {
                W2BrowseVisualEffect(material: .sidebar)
            }
            tint.opacity(opacity)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// `NSVisualEffectView` blending behind the window.
struct W2BrowseVisualEffect: NSViewRepresentable {
    let material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
    }
}
