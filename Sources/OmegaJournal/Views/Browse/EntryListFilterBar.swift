import SwiftUI
import OmegaJournalCore

// MARK: - Filter Bar

struct FilterBar: View {
    @Bindable var vm: JournalViewModel
    var theme = ThemeManager.shared

    /// Tag chips shown in the panel before the rest scroll out of reach.
    static let tagChipLimit = 14

    static func tagChoices(_ ordered: [String], selected: Set<String>) -> [String] {
        ShellTagChoices.visible(ordered, selected: selected, limit: tagChipLimit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("FILTERS")
                    .font(OmegaTheme.font(.meta, .semibold))
                    .tracking(0.7)
                    .foregroundColor(theme.secondaryTextColor)
                Spacer()
                if vm.filter.isActive {
                    Button("Clear filters") { vm.filter = .empty }
                        .accessibilityLabel("Clear all filters")
                        .buttonStyle(.plain)
                        .font(OmegaTheme.font(.meta, .medium))
                        .foregroundColor(theme.accentColor)
                }
            }

            // Mood chips + date range
            HStack(spacing: 4) {
                ForEach(Mood.allCases) { mood in
                    let on = vm.filter.moods.contains(mood)
                    Button {
                        if on { vm.filter.moods.remove(mood) } else { vm.filter.moods.insert(mood) }
                    } label: {
                        Text(mood.face)
                            .font(OmegaTheme.font(.caption))
                            .frame(width: OmegaTheme.scaled(24), height: OmegaTheme.scaled(22))
                            .background(
                                RoundedRectangle(cornerRadius: OmegaTheme.Radius.chip)
                                    .fill(on ? mood.color.opacity(0.28) : theme.cardColor.opacity(0.5))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: OmegaTheme.Radius.chip)
                                    .strokeBorder(on ? mood.color.opacity(0.7) : .clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .omegaTooltip(mood.label)
                    // The emoji alone reads as e.g. "grinning face", not the mood.
                    .accessibilityLabel(A11yDescriptions.filterChipLabel(kind: "mood", name: mood.label))
                    .accessibilityValue(A11yDescriptions.filterChipValue(isOn: on))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }

                Spacer()

                Picker("", selection: $vm.filter.dateRange) {
                    ForEach(EntryFilter.DateRange.allCases) { r in
                        Text(r.rawValue).tag(r)
                    }
                }
                .labelsHidden()
                .font(OmegaTheme.font(.meta))
                .fixedSize()
                .accessibilityLabel("Date range")
            }

            // Toggles get their own row so labels never wrap mid-word in a
            // narrow list column; the length stepper sits on the next row.
            HStack(spacing: 5) {
                toggle("Favorites", "star.fill", $vm.filter.favoritesOnly)
                toggle("Pinned", "pin.fill", $vm.filter.pinnedOnly)
                toggle("Files", "paperclip", $vm.filter.withAttachmentsOnly)
                Spacer(minLength: 0)
            }

            HStack(spacing: 5) {
                Text("Minimum words")
                    .font(OmegaTheme.font(.meta))
                    .foregroundColor(theme.secondaryTextColor)
                Stepper("Minimum words", value: $vm.filter.minWords, in: 0...2000, step: 50)
                    .labelsHidden()
                    .accessibilityValue("\(vm.filter.minWords) words")
                Text("\(vm.filter.minWords)")
                    .font(OmegaTheme.font(.meta, design: .rounded))
                    .foregroundColor(theme.bodyTextColor)
                    .monospacedDigit()
                    .fixedSize()
                Spacer(minLength: 0)
            }

            // Tag chips
            if !vm.allTags.isEmpty || !vm.filter.tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        // Most-used tags first; an active tag filter is always
                        // listed even when it is not among them, so it can be
                        // seen and turned off here.
                        ForEach(Self.tagChoices(vm.allTags.map(\.tag), selected: vm.filter.tags), id: \.self) { tag in
                            let on = vm.filter.tags.contains(tag)
                            Button {
                                if on { vm.filter.tags.remove(tag) } else { vm.filter.tags.insert(tag) }
                            } label: {
                                Text("#\(tag)")
                                    .font(OmegaTheme.font(.meta, on ? .semibold : .regular))
                                    .foregroundColor(on ? theme.accentColor : theme.secondaryTextColor)
                                    .padding(.horizontal, OmegaTheme.Spacing.sm)
                                    .padding(.vertical, OmegaTheme.Spacing.xxs)
                                    .background(
                                        Capsule().fill(on ? theme.accentColor.opacity(0.2) : theme.cardColor.opacity(0.5))
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(A11yDescriptions.filterChipLabel(kind: "tag", name: tag))
                            .accessibilityValue(A11yDescriptions.filterChipValue(isOn: on))
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
            }
        }
        .padding(.horizontal, OmegaTheme.Spacing.m)
        .padding(.vertical, OmegaTheme.Spacing.ms)
        .background(theme.cardColor.opacity(0.35))
    }

    func toggle(_ label: String, _ icon: String, _ binding: Binding<Bool>) -> some View {
        Button { binding.wrappedValue.toggle() } label: {
            HStack(spacing: 3) {
                Image(systemName: icon).font(OmegaTheme.font(.meta))
                Text(label).font(OmegaTheme.font(.meta, binding.wrappedValue ? .semibold : .regular))
                    .lineLimit(1)
            }
            .fixedSize()
            .foregroundColor(binding.wrappedValue ? theme.accentColor : theme.secondaryTextColor)
            .padding(.horizontal, OmegaTheme.Spacing.sm)
            .padding(.vertical, OmegaTheme.Spacing.xs)
            .background(
                Capsule().fill(binding.wrappedValue ? theme.accentColor.opacity(0.18) : theme.cardColor.opacity(0.5))
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(A11yDescriptions.filterChipLabel(kind: "", name: label))
        .accessibilityValue(A11yDescriptions.filterChipValue(isOn: binding.wrappedValue))
        .accessibilityAddTraits(binding.wrappedValue ? [.isSelected] : [])
    }
}
