import SwiftUI

/// Offers to track a provider on the dashboard when a usable login of it is
/// sitting there unused: one row per such provider, Codex's first.
///
/// Deliberately an invitation and not a second switch. The permanent control
/// lives in Settings under Providers, and duplicating an on/off in two places
/// is how a settings surface starts feeling like a maze. What the dashboard
/// owes the user is discovery: you should not have to already know the feature
/// exists to find it. Once tracking is on, the row disappears for good and the
/// provider's section takes its place.
struct ProviderInvitationRows: View {
    @EnvironmentObject private var providersStore: ProvidersStore

    var body: some View {
        ForEach(providersStore.orderedStores, id: \.descriptor.id) { store in
            ProviderInvitationRow(store: store)
        }
    }
}

/// One provider's invitation. Observes the provider's store, whose login
/// state it reads.
struct ProviderInvitationRow: View {
    @ObservedObject var store: ProviderUsageStore
    @EnvironmentObject private var settingsStore: SettingsStore

    @State private var isDismissed: Bool

    init(store: ProviderUsageStore) {
        self.store = store
        _isDismissed = State(initialValue: UserDefaults.standard.bool(forKey: Self.dismissedKey(store.descriptor.id)))
    }

    /// Codex keeps the key it shipped with, so a dismissal made in 6.x
    /// holds; a later provider's carries its id.
    static func dismissedKey(_ provider: ProviderID) -> String {
        provider == .codex ? "codexInvitationDismissed" : "provider.\(provider.rawValue).invitationDismissed"
    }

    private var provider: ProviderID { store.descriptor.id }

    /// A login that cannot be tracked, or one that has expired, is not an
    /// invitation: turning tracking on would only produce an error. Nor is
    /// a login with no sign of the provider's own tool (a bare gh login for
    /// GitHub Copilot, `ProviderOffer`). A custom source is never invited:
    /// the user added it, so one that is off was switched off on purpose.
    private var shouldShow: Bool {
        !isDismissed
            && !store.descriptor.isCustomSource
            && ProviderOffer.invites(
                auth: store.auth,
                suggests: store.suggestsTracking,
                isTracked: settingsStore.isProviderEnabled(provider)
            )
    }

    var body: some View {
        if shouldShow {
            let name = store.descriptor.displayName
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DS.Palette.brandPrimary)

                Text(String(format: String(localized: "monitoring.provider.invitation"), name))
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                Button {
                    settingsStore.setProviderEnabled(provider, true)
                } label: {
                    Text(String(format: String(localized: "monitoring.provider.invitation.enable"), name))
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(DS.Palette.brandPrimary.opacity(0.22))
                        )
                        .foregroundStyle(DS.Palette.brandPrimary)
                }
                .buttonStyle(.plain)

                Button {
                    isDismissed = true
                    UserDefaults.standard.set(true, forKey: Self.dismissedKey(provider))
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.35))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("monitoring.codex.invitation.dismiss"))
            }
            .padding(.horizontal, DS.Spacing.sm)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                    .fill(Color.white.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                            .stroke(DS.Palette.brandPrimary.opacity(0.18), lineWidth: 1)
                    )
            )
        }
    }
}
