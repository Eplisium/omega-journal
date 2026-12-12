import SwiftUI
import OmegaJournalCore

// MARK: - Reflective privacy scope (Calendar + Insights)
//
// One control owns the auth-gated "include private entries" rule for both
// reflective pages; `ReflectionScopeBar` is its presentation.

/// The private-entries scope for a reflective page. Including private
/// entries always needs an authenticated session: the toggle only exists
/// while authenticated, a toggle that races a lock is refused, and the
/// unlock button authenticates first.
struct ReflectiveScopeControl: View {
    var vm: JournalViewModel
    /// The effective (auth-gated) visibility the page is showing.
    let visibility: AnalyticsVisibility
    let excludedCount: Int
    /// e.g. "this period", "September 2026".
    let scopeNoun: String
    let surfaceName: String

    private var auth: BiometricAuth { vm.auth }

    var body: some View {
        ReflectionScopeBar(
            visibility: visibility,
            excludedCount: excludedCount,
            scopeNoun: scopeNoun,
            isAuthenticated: auth.isAuthenticated,
            includePrivate: Binding(
                get: { [vm] in vm.analyticsVisibility == .includePrivate },
                set: { [vm, auth] include in
                    let next = Self.visibility(afterToggle: include, isAuthenticated: auth.isAuthenticated,
                                               current: vm.analyticsVisibility)
                    if next != vm.analyticsVisibility { vm.analyticsVisibility = next }
                }
            ),
            onUnlock: { Self.requestInclusion(vm: vm) },
            surfaceName: surfaceName
        )
    }

    /// The stored preference after the toggle is flipped: unchanged unless
    /// the session is authenticated.
    static func visibility(afterToggle includePrivate: Bool, isAuthenticated: Bool,
                           current: AnalyticsVisibility) -> AnalyticsVisibility {
        guard isAuthenticated else { return current }
        return includePrivate ? .includePrivate : .visibleOnly
    }

    /// Authenticates, then includes private entries (unlock button, and
    /// Insights' "Include private" empty-state action).
    static func requestInclusion(vm: JournalViewModel, auth: BiometricAuth = .shared) {
        Task { @MainActor in
            guard await auth.authenticate() else { return }
            vm.analyticsVisibility = .includePrivate
        }
    }
}

// MARK: - Compact privacy scope bar

/// One quiet line that says which privacy scope a reflective surface uses and
/// how many private entries it leaves out — replacing the old two-line
/// "Reflective scope" card. It only renders the existing inclusion rule:
/// including private entries still needs an authenticated session.
struct ReflectionScopeBar: View {
    let visibility: AnalyticsVisibility
    let excludedCount: Int
    /// e.g. "this period", "September 2026".
    let scopeNoun: String
    let isAuthenticated: Bool
    @Binding var includePrivate: Bool
    let onUnlock: () -> Void
    var surfaceName: String = "Insights"

    private let theme = ThemeManager.shared

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: visibility == .includePrivate ? "eye" : "lock.fill")
                .font(OmegaTheme.font(.meta, .semibold))
                .foregroundStyle(theme.accentColor)
                .accessibilityHidden(true)
            Text(ReflectionScopeCopy.line(visibility: visibility, excludedCount: excludedCount, scopeNoun: scopeNoun))
                .font(OmegaTheme.font(.meta, .medium))
                .foregroundStyle(theme.secondaryTextColor)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            if isAuthenticated {
                Toggle("Include private", isOn: $includePrivate)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(OmegaTheme.font(.meta, .medium))
                    .foregroundStyle(theme.bodyTextColor)
                    .accessibilityLabel("Include private entries in \(surfaceName)")
            } else {
                Button(action: onUnlock) {
                    Label("Unlock to include", systemImage: "lock.open")
                        .font(OmegaTheme.font(.meta, .semibold))
                        .foregroundStyle(theme.accentColor)
                }
                .buttonStyle(.plain)
                .omegaTooltip("Authenticate before including private entries")
                .accessibilityHint("Authenticates before private entries can be included")
            }
        }
        .padding(.horizontal, OmegaTheme.Spacing.m)
        .padding(.vertical, OmegaTheme.Spacing.s)
        .background(Capsule().fill(theme.accentColor.opacity(0.07)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Privacy scope")
    }
}
