import SwiftUI

/// The on/off binding of any provider's tracking, for a `Toggle` that the
/// caller draws in its own style (Settings > Providers, onboarding).
///
/// Claude and Codex bind straight to their `@Published` switches, as they
/// always have. Any other provider has no stored property to bind to: its
/// switch is `SettingsStore.isProviderEnabled` / `setProviderEnabled`, a
/// function pair, and a `$` binding to a computed value is the re-evaluation
/// loop AGENTS.md bans. So it gets a local `@State`, mirrored both ways with
/// `onChange`.
struct ProviderTrackingSwitch<Content: View>: View {
    let provider: ProviderID
    @ViewBuilder let content: (Binding<Bool>) -> Content

    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var isOn: Bool

    /// `isOn` is the switch's state when the view appears, read by the
    /// caller from `settingsStore.isProviderEnabled(provider)`, so the
    /// toggle does not draw off for a frame before `onAppear` corrects it.
    init(provider: ProviderID, isOn: Bool, @ViewBuilder content: @escaping (Binding<Bool>) -> Content) {
        self.provider = provider
        self.content = content
        self._isOn = State(initialValue: isOn)
    }

    var body: some View {
        switch provider {
        case .claude:
            content($settingsStore.claudeEnabled)
        case .codex:
            content($settingsStore.codexEnabled)
        default:
            content($isOn)
                .onAppear { isOn = settingsStore.isProviderEnabled(provider) }
                .onChange(of: settingsStore.isProviderEnabled(provider)) { _, stored in
                    if isOn != stored { isOn = stored }
                }
                .onChange(of: isOn) { _, wanted in
                    if settingsStore.isProviderEnabled(provider) != wanted {
                        settingsStore.setProviderEnabled(provider, wanted)
                    }
                }
        }
    }
}
