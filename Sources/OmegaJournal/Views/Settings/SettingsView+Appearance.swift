import SwiftUI
import AppKit
import OmegaJournalCore

// MARK: - Settings: Appearance pane

extension SettingsView {
    func themeCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: .verbatim(card.title),
            icon: card.icon,
            footnote: "Each card previews the sidebar, an entry card and the accent color. Use Custom Colors below to make your own."
        ) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                ForEach(ThemePresets.all) { preset in
                    themePresetButton(preset)
                }
            }
            if let preset = theme.currentPreset {
                SettingsRowDivider()
                SettingsRow(
                    title: "Accent override",
                    subtitle: theme.accentOverrides[preset.name] == nil ? "Using \(preset.name)'s default accent" : "Custom accent for \(preset.name)"
                ) {
                    HStack(spacing: 8) {
                        ColorPicker("Accent for \(preset.name)", selection: accentOverrideBinding(for: preset), supportsOpacity: false)
                            .labelsHidden()
                        if theme.accentOverrides[preset.name] != nil {
                            SettingsPillButton(title: "Reset", icon: "arrow.counterclockwise", prominent: false) {
                                theme.setAccentOverride(nil, for: preset.name)
                            }
                        }
                    }
                }
            }
        }
    }

    func textSizeCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: .verbatim(card.title),
            icon: card.icon,
            footnote: "Scales the sidebar, lists, reader and labels. The editor keeps its own size control and scales with this too."
        ) {
            SettingsRow(title: "Text size") {
                Picker("Text size", selection: Binding(
                    get: { TextSizeSettings.shared.size },
                    set: { TextSizeSettings.shared.set($0) }
                )) {
                    ForEach(TextSizeScale.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: SettingsControlWidth.wideSegmented)
            }
        }
    }

    func systemAppearanceCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: .verbatim(card.title),
            icon: card.icon,
            footnote: "When on, Omega Journal switches between your light and dark theme whenever macOS does."
        ) {
            SettingsRow(title: "Match macOS light and dark mode") {
                Toggle("Match macOS light and dark mode", isOn: Binding(
                    get: { theme.followSystem },
                    set: { theme.setFollowSystem($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            if theme.followSystem {
                SettingsRowDivider()
                SettingsRow(title: "Theme in light mode") {
                    Picker("Theme in light mode", selection: Binding(
                        get: { theme.lightPresetName },
                        set: { theme.setPair(light: $0) }
                    )) {
                        ForEach(ThemePresets.lightPresets) { Text($0.name).tag($0.name) }
                    }
                    .labelsHidden()
                    .frame(width: SettingsControlWidth.menu)
                }
                SettingsRowDivider()
                SettingsRow(title: "Theme in dark mode") {
                    Picker("Theme in dark mode", selection: Binding(
                        get: { theme.darkPresetName },
                        set: { theme.setPair(dark: $0) }
                    )) {
                        ForEach(ThemePresets.darkPresets) { Text($0.name).tag($0.name) }
                    }
                    .labelsHidden()
                    .frame(width: SettingsControlWidth.menu)
                }
            }
        }
    }

    func readingCard(_ card: SettingsCardID) -> some View {
        SettingsCard(
            title: .verbatim(card.title),
            icon: card.icon,
            footnote: "Font and line width apply to reading and writing alike. A narrower column is easier on the eyes for long entries."
        ) {
            SettingsRow(title: "Font", subtitle: "Reading and writing") {
                Picker("Font", selection: $textFamily) {
                    Text("Set separately").tag("")
                    ForEach(ReadingTextFamily.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .labelsHidden()
                .frame(width: SettingsControlWidth.menu)
            }
            // The reader's own style only matters while the font is set
            // separately (the editor's is in its Focus settings).
            if textFamily.isEmpty {
                SettingsRowDivider()
                SettingsRow(title: "Reader font style", subtitle: "The editor's font is in its Focus settings") {
                    Picker("Reading font style", selection: $readingFontDesign) {
                        ForEach(ReadingPreferences.fontDesignOptions, id: \.raw) { option in
                            Text(option.label).tag(option.raw)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: SettingsControlWidth.segmented)
                }
            }
            SettingsRowDivider()
            SettingsRow(title: "Line width", subtitle: "Reading and writing") {
                Picker("Line width", selection: $lineWidth) {
                    ForEach(ReadingLineWidth.allCases) { Text($0.label).tag($0.rawValue) }
                    Text("Custom").tag("")
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: SettingsControlWidth.segmented)
            }
            // The free slider only applies while the line width is Custom.
            if lineWidth.isEmpty {
                SettingsRowDivider()
                SettingsRow(title: "Custom width", subtitle: "\(String(Int(ReadingPreferences.clampedWidth(readingMaxWidth)))) pt") {
                    Slider(value: $readingMaxWidth, in: ReadingPreferences.widthRange, step: 20)
                        .frame(width: SettingsControlWidth.slider)
                        .accessibilityLabel("Reading maximum width")
                }
            }
            SettingsRowDivider()
            SettingsRow(title: "Cover image", subtitle: "Show an entry's first image above its title") {
                Toggle("Show cover image", isOn: $readingShowCover).labelsHidden().toggleStyle(.switch)
            }
        }
    }

    func customColorsCard(_ card: SettingsCardID) -> some View {
        SettingsCard(title: .verbatim(card.title), icon: card.icon) {
            SettingsRow(title: "Accent") {
                ColorPicker("Accent color", selection: $customColors.accent, supportsOpacity: false)
                    .labelsHidden()
            }
            SettingsRowDivider()
            SettingsRow(title: "Background") {
                ColorPicker("Background color", selection: $customColors.background, supportsOpacity: false)
                    .labelsHidden()
            }
            SettingsRowDivider()
            SettingsRow(title: "Sidebar") {
                ColorPicker("Sidebar color", selection: $customColors.sidebar, supportsOpacity: false)
                    .labelsHidden()
            }
            SettingsRowDivider()
            SettingsRow(title: "Cards") {
                ColorPicker("Card color", selection: $customColors.card, supportsOpacity: false)
                    .labelsHidden()
            }
            if customContrast < ContrastChecker.minimumBodyRatio {
                SettingsRowDivider()
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(theme.warningColor)
                        .accessibilityHidden(true)
                    Text("Low contrast: body text on these colors is \(String(format: "%.1f", customContrast)):1 (WCAG recommends at least 4.5:1). Try a darker or lighter background.")
                        .font(OmegaTheme.metaFont)
                        .foregroundStyle(theme.warningColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            SettingsRowDivider()
            HStack {
                Spacer()
                SettingsPillButton(title: "Apply Custom Theme", icon: "checkmark.circle.fill", prominent: true) {
                    theme.applyCustom(
                        accent: customColors.accent,
                        background: customColors.background,
                        sidebar: customColors.sidebar,
                        card: customColors.card
                    )
                }
            }
            .padding(.top, 6)
        }
    }

    private var customContrast: Double {
        ThemeManager.contrast(background: customColors.background, sidebar: customColors.sidebar, card: customColors.card)
    }

    private func accentOverrideBinding(for preset: ThemePreset) -> Binding<Color> {
        Binding(
            get: { theme.accentOverride(for: preset.name) ?? Color(hex: preset.accent) ?? theme.accentColor },
            set: { theme.setAccentOverride($0, for: preset.name) }
        )
    }

    /// Swatch card with a live mini-preview (sidebar, card, text lines, accent).
    private func themePresetButton(_ preset: ThemePreset) -> some View {
        let isSelected = theme.themeName == preset.name
        let accent = Color(hex: theme.effectiveAccentHex(for: preset)) ?? theme.accentColor
        let bg = Color(hex: preset.background) ?? .black
        let sidebar = Color(hex: preset.sidebar) ?? .black
        let card = Color(hex: preset.card) ?? .black
        let text = Color(hex: preset.body) ?? .white
        let secondary = Color(hex: preset.secondary) ?? .gray
        return Button { theme.applyTheme(named: preset.name) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 0) {
                    sidebar
                        .frame(width: 26)
                        .overlay(alignment: .top) {
                            VStack(alignment: .leading, spacing: 4) {
                                Capsule().fill(accent).frame(width: 14, height: 4)
                                Capsule().fill(secondary.opacity(0.6)).frame(width: 14, height: 3)
                                Capsule().fill(secondary.opacity(0.6)).frame(width: 10, height: 3)
                            }
                            .padding(.top, 8)
                        }
                    ZStack(alignment: .topLeading) {
                        bg
                        VStack(alignment: .leading, spacing: 5) {
                            Capsule().fill(text).frame(width: 46, height: 5)
                            RoundedRectangle(cornerRadius: OmegaTheme.Radius.xs, style: .continuous)
                                .fill(card)
                                .frame(height: 24)
                                .overlay(alignment: .leading) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Capsule().fill(text.opacity(0.85)).frame(width: 52, height: 3)
                                        Capsule().fill(secondary).frame(width: 36, height: 3)
                                    }
                                    .padding(.leading, 6)
                                }
                            Capsule().fill(accent).frame(width: 30, height: 6)
                        }
                        .padding(8)
                    }
                }
                .frame(height: 76)
                .clipShape(RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous).strokeBorder(theme.borderColor, lineWidth: 1))

                HStack(spacing: 6) {
                    Text(preset.name)
                        .font(OmegaTheme.font(.caption, isSelected ? .semibold : .medium))
                        .foregroundStyle(theme.titleTextColor)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(OmegaTheme.font(.caption))
                            .foregroundStyle(theme.accentColor)
                    }
                }
                Text(preset.blurb)
                    .font(OmegaTheme.metaFont)
                    .foregroundStyle(theme.secondaryTextColor)
                    .lineLimit(1)
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: OmegaTheme.Radius.card, style: .continuous)
                    .fill(isSelected ? theme.accentColor.opacity(0.14) : theme.cardColor.opacity(0.4))
            )
            .overlay(
                RoundedRectangle(cornerRadius: OmegaTheme.Radius.card, style: .continuous)
                    .strokeBorder(isSelected ? theme.accentColor : .clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(preset.name) theme, \(preset.isDark ? "dark" : "light")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
