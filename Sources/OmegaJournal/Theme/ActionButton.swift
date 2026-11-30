import SwiftUI

// MARK: - Action Button

/// Source-compatible wrapper for the reader/editor toolbar buttons: it draws
/// through `OmegaIconButton` (the app's single icon-button component) at the
/// large size, so both share hover, active, destructive, glass and tooltip
/// behaviour. New code should call `OmegaIconButton(…, control: .large)`.
struct ActionButton: View {
    let icon: String, color: Color, active: Bool
    let tooltip: String
    let isDestructive: Bool
    let action: () -> Void

    init(icon: String, color: Color, active: Bool, tooltip: String = "", isDestructive: Bool = false, action: @escaping () -> Void) {
        self.icon = icon
        self.color = color
        self.active = active
        self.tooltip = tooltip
        self.isDestructive = isDestructive
        self.action = action
    }

    /// VoiceOver label: the tooltip, or a readable name for the symbol —
    /// never the raw SF Symbol id ("list.bullet.indent").
    static func accessibilityLabel(tooltip: String, icon: String) -> String {
        if !tooltip.isEmpty { return tooltip }
        let base = icon.split(separator: ".").first.map(String.init) ?? icon
        return base.prefix(1).uppercased() + base.dropFirst()
    }

    var body: some View {
        OmegaIconButton(systemImage: icon,
                        accessibilityLabel: Self.accessibilityLabel(tooltip: tooltip, icon: icon),
                        size: .bodyLarge, isActive: active, control: .large,
                        tint: color, isDestructive: isDestructive, action: action)
    }
}
