import SwiftUI

// MARK: - Go to date

/// "Go to date…" for the Calendar header: a capsule button drawn like the
/// Today pill that opens a graphical date picker in a popover. Replaces the
/// bare compact `DatePicker` ("11/29/2026" + stepper) that matched no other
/// control in the header.
struct W2BrowseGoToDateButton: View {
    @Binding var selection: Date

    @State private var isPresented = false
    @State private var isHovered = false
    @State private var draft = Date()
    private let theme = ThemeManager.shared

    var body: some View {
        Button {
            draft = selection
            isPresented = true
        } label: {
            Label("Go to date…", systemImage: "calendar")
                .labelStyle(.titleAndIcon)
                .font(OmegaTheme.font(.caption, .semibold))
                .foregroundStyle(theme.accentColor)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, OmegaTheme.Spacing.ml)
                .frame(height: OmegaTheme.scaled(W2BrowseCalendarHeader.controlHeight))
                .ojGlass(.toolbarControl, in: Capsule(), interactive: true) {
                    $0.background(Capsule().fill(theme.accentColor.opacity(isHovered ? 0.22 : 0.14)))
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .omegaTooltip("Pick any date to show")
        .accessibilityLabel("Go to date")
        .accessibilityHint("Opens a calendar to pick a date")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .trailing, spacing: OmegaTheme.Spacing.s) {
                DatePicker("Date", selection: $draft, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                HStack(spacing: OmegaTheme.Spacing.s) {
                    Button("Cancel") { isPresented = false }
                        .keyboardShortcut(.cancelAction)
                    Button("Go") {
                        selection = draft
                        isPresented = false
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(OmegaTheme.Spacing.m)
        }
    }
}

/// Shared geometry for the Calendar header controls (segmented picker,
/// month stepper, Today, Go to date) so they line up at one height.
enum W2BrowseCalendarHeader {
    static let controlHeight: CGFloat = 30
}
