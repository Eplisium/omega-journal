import SwiftUI
import OmegaJournalCore

// MARK: - Settings card

/// The one container for settings content: a small section header (icon chip +
/// name) above a rounded card body, with an optional footnote underneath.
/// Build every settings pane from these so new areas stay consistent.
struct SettingsCard<Content: View>: View {
    let title: CopyText
    let icon: String
    var footnote: CopyText?
    let content: Content

    private let theme = ThemeManager.shared

    /// Literal copy (localisable); pass `.verbatim(x)` for runtime text.
    init(
        title: CopyText,
        icon: String,
        footnote: CopyText? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.footnote = footnote
        self.content = content()
    }

    /// Runtime strings, rendered verbatim.
    @_disfavoredOverload
    init<S: StringProtocol>(
        title: S,
        icon: String,
        footnote: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.init(title: .verbatim(String(title)), icon: icon, footnote: footnote.verbatimCopy, content: content)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(OmegaTheme.font(.meta, .semibold))
                    .foregroundStyle(theme.accentColor)
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: OmegaTheme.Radius.chip, style: .continuous)
                            .fill(theme.accentColor.opacity(0.14))
                    )
                title.text
                    .font(OmegaTheme.font(.meta, .semibold))
                    .tracking(0.5)
                    .foregroundStyle(theme.secondaryTextColor)
            }

            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .ojPanel(fill: 0.45, radius: OmegaTheme.Radius.card)

            if let footnote {
                footnote.text
                    .font(OmegaTheme.font(.meta))
                    .foregroundStyle(theme.secondaryTextColor)
                    .padding(.leading, 2)
            }
        }
    }
}

// MARK: - Settings rows

/// Standard settings row: label (+ optional subtitle/icon) on the left, any
/// trailing control on the right. Pair with `SettingsRowDivider` between rows.
struct SettingsRow<Trailing: View>: View {
    let title: CopyText
    var subtitle: CopyText?
    var icon: String?
    let trailing: Trailing

    private let theme = ThemeManager.shared

    /// Literal copy (localisable); pass `.verbatim(x)` for runtime text.
    init(
        title: CopyText,
        subtitle: CopyText? = nil,
        icon: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.trailing = trailing()
    }

    /// Runtime strings, rendered verbatim.
    @_disfavoredOverload
    init<S: StringProtocol>(
        title: S,
        subtitle: String? = nil,
        icon: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(title: .verbatim(String(title)), subtitle: subtitle.verbatimCopy, icon: icon, trailing: trailing)
    }

    var body: some View {
        HStack(spacing: 10) {
            if let icon {
                Image(systemName: icon)
                    .font(OmegaTheme.font(.caption))
                    .foregroundStyle(theme.accentColor)
                    .frame(width: 18)
            }
            VStack(alignment: .leading, spacing: 2) {
                title.text
                    .font(OmegaTheme.font(.caption, .medium))
                    .foregroundStyle(theme.titleTextColor)
                if let subtitle {
                    subtitle.text
                        .font(OmegaTheme.font(.meta))
                        .foregroundStyle(theme.secondaryTextColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.vertical, 5)
    }
}

/// The few widths settings controls use, so pickers, sliders and fields line
/// up from card to card instead of each picking its own size (native
/// Settings panes right-align controls of one width per kind).
enum SettingsControlWidth {
    /// Pop-up menus (theme pairs, fonts, lock timeouts).
    static let menu: CGFloat = 200
    /// Segmented pickers with two to four short options.
    static let segmented: CGFloat = 240
    /// Segmented pickers with five or more options (text size).
    static let wideSegmented: CGFloat = 300
    /// Sliders.
    static let slider: CGFloat = 200
    /// Text and password fields.
    static let field: CGFloat = 240
}

/// Read-only label/value row for stats and metadata.
struct SettingsValueRow: View {
    let title: CopyText
    /// Data (counts, sizes, paths): always verbatim.
    let value: String

    private let theme = ThemeManager.shared

    /// Literal label (localisable).
    init(title: CopyText, value: String) {
        self.title = title
        self.value = value
    }

    /// Runtime label, rendered verbatim.
    @_disfavoredOverload
    init<S: StringProtocol>(title: S, value: String) {
        self.init(title: .verbatim(String(title)), value: value)
    }

    var body: some View {
        HStack(spacing: 10) {
            // Same label style as `SettingsRow`, so value rows line up with
            // the control rows around them.
            title.text
                .font(OmegaTheme.font(.caption, .medium))
                .foregroundStyle(theme.titleTextColor)
            Spacer(minLength: 12)
            Text(value)
                .font(OmegaTheme.font(.caption, design: .rounded))
                .foregroundStyle(theme.secondaryTextColor)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

/// Hairline between rows inside a `SettingsCard`.
struct SettingsRowDivider: View {
    private let theme = ThemeManager.shared

    var body: some View {
        Rectangle()
            .fill(theme.secondaryTextColor.opacity(0.12))
            .frame(height: 1)
    }
}

// MARK: - Settings action button

/// The one action-button look in Settings: a native push button with an
/// icon, so every pane uses the same control style as the system (and as the
/// plain `Button`s in the backup and import cards). `prominent` marks the
/// pane's primary action; `destructive` uses the destructive role.
struct SettingsPillButton: View {
    let title: CopyText
    let icon: String
    var prominent: Bool = false
    var destructive: Bool = false
    let action: () -> Void

    /// Literal title (localisable).
    init(title: CopyText, icon: String, prominent: Bool = false, destructive: Bool = false,
         action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.prominent = prominent
        self.destructive = destructive
        self.action = action
    }

    /// Runtime title, rendered verbatim.
    @_disfavoredOverload
    init<S: StringProtocol>(title: S, icon: String, prominent: Bool = false, destructive: Bool = false,
         action: @escaping () -> Void) {
        self.init(title: .verbatim(String(title)), icon: icon, prominent: prominent, destructive: destructive, action: action)
    }

    var body: some View {
        if prominent {
            button.buttonStyle(.borderedProminent)
        } else {
            button.buttonStyle(.bordered)
        }
    }

    private var button: some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            Label { title.text } icon: { Image(systemName: icon) }
                .lineLimit(1)
                .fixedSize()
        }
        .controlSize(.regular)
    }
}

// MARK: - Goal target field

/// Click-to-edit numeric field for goal targets. Commits on Return or when
/// focus leaves; values clamp to 1...10000. Replaces the old Stepper, whose
/// arrows silently failed and looked out of place.
struct GoalTargetField: View {
    let target: Int
    let unit: String
    var label: String = "Target"
    let onCommit: (Int) -> Void

    private let theme = ThemeManager.shared
    @State private var text: String
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    init(
        target: Int,
        unit: String,
        label: String = "Target",
        onCommit: @escaping (Int) -> Void
    ) {
        self.target = target
        self.unit = unit
        self.label = label
        self.onCommit = onCommit
        self._text = State(initialValue: String(target))
    }

    var body: some View {
        HStack(spacing: 5) {
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(OmegaTheme.font(.caption, .semibold, design: .rounded))
                .foregroundStyle(theme.titleTextColor)
                .multilineTextAlignment(.trailing)
                .frame(width: 48)
                .focused($isFocused)
                .onSubmit(commit)
            // A fixed unit column keeps every goal field the same width
            // ("words" and "entries" no longer make ragged edges).
            Text(unit)
                .font(OmegaTheme.font(.meta))
                .foregroundStyle(theme.secondaryTextColor)
                .frame(width: 44, alignment: .leading)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous)
                .fill(theme.secondaryTextColor.opacity(isFocused ? 0.12 : 0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous)
                .strokeBorder(
                    isFocused
                        ? theme.accentColor.opacity(0.7)
                        : theme.secondaryTextColor.opacity(isHovered ? 0.28 : 0.16),
                    lineWidth: 1
                )
        )
        .onHover { isHovered = $0 }
        .onChange(of: isFocused) { _, focused in
            if !focused { commit() }
        }
        .onChange(of: target) { _, newValue in
            // Keep the field in sync when the target changes elsewhere,
            // without stomping on in-progress typing.
            if !isFocused, text != "\(newValue)" { text = "\(newValue)" }
        }
        .accessibilityLabel(label)
    }

    private func commit() {
        // Digits-only parse so values pasted with separators ("1,500") work.
        let parsed = Int(text.filter(\.isNumber)) ?? target
        let clamped = max(1, min(parsed, 10000))
        text = "\(clamped)"
        if clamped != target {
            onCommit(clamped)
        }
    }
}
