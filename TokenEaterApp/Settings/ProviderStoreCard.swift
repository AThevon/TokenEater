import SwiftUI

/// The Settings card of a provider that is not Claude: Codex's, and the one
/// of any provider registered after it, built from the provider's
/// descriptor (name, mark, login command, capabilities) and its own store
/// (login, plan, connection checks).
///
/// Codex keeps the card it has had since 6.0, word for word: its status
/// sentences (`connectionStatus`) already name ChatGPT and `codex login`,
/// so it needs no login row under them. Every other provider says where it
/// stands in the shared words of `ProviderConnectionSummary`, offers its
/// login command ready to copy when that is the way forward, and lists what
/// it supports, since a provider the user just turned on is exactly when
/// "so what do I get" is asked.
struct ProviderStoreCard<Extra: View>: View {
    @ObservedObject var store: ProviderUsageStore
    /// Non-empty when this is the last provider on (see `ProviderCard`).
    let lockedReason: String
    /// The supported-features line. Off where the host shows no coverage
    /// matrix context to go with it.
    var showsSupport: Bool = true
    /// What belongs to this provider alone, at the top of the footer
    /// (Gemini's source and Google Cloud project). Empty for the others.
    private let extra: () -> Extra
    private let hasExtra: Bool

    init(
        store: ProviderUsageStore,
        lockedReason: String,
        showsSupport: Bool = true,
        @ViewBuilder extra: @escaping () -> Extra
    ) {
        self.store = store
        self.lockedReason = lockedReason
        self.showsSupport = showsSupport
        self.extra = extra
        self.hasExtra = true
    }

    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var themeStore: ThemeStore

    @State private var isTesting = false
    @State private var isResetting = false
    @State private var result: ConnectionTestResult?

    private var descriptor: ProviderDescriptor { store.descriptor }
    private var id: ProviderID { descriptor.id }
    private var isTracked: Bool { settingsStore.isProviderEnabled(id) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            ProviderTrackingSwitch(provider: id, isOn: isTracked) { enabled in
                ProviderCard(
                    provider: id,
                    name: descriptor.displayName,
                    isEnabled: isTracked,
                    isLive: isTracked && store.auth.isTrackable && !store.auth.isExpired(),
                    status: status,
                    lockedReason: lockedReason,
                    enabled: enabled
                ) {
                    HStack(spacing: 6) {
                        providerResetButton(isRunning: isResetting, action: reset)
                        providerCheckButton(isRunning: isTesting, action: check)
                    }
                } footer: {
                    footer
                }
            }
            ProviderResultLine(message: result?.message, success: result?.success ?? false)
        }
    }

    // MARK: - Status

    private var summary: ProviderConnectionSummary {
        ProviderConnectionSummary(
            descriptor: descriptor,
            auth: store.auth,
            plan: store.plan,
            loginRefused: store.isEnabled && store.errorState == .tokenUnavailable
        )
    }

    private var status: String {
        switch id {
        case .codex: return store.connectionStatus
        default: return summary.statusLine
        }
    }

    // MARK: - Footer

    @ViewBuilder
    private var footer: some View {
        switch id {
        case .codex:
            EmptyView()
        default:
            let summary = summary
            let supported = supportedFeatures
            if hasExtra || summary.needsLogin || summary.state == .notInstalled || (showsSupport && !supported.isEmpty) {
                VStack(alignment: .leading, spacing: 6) {
                    extra()
                    if summary.needsLogin {
                        loginRow
                    } else if summary.state == .notInstalled, let url = descriptor.setup.helpURL {
                        Link(destination: url) {
                            Label(
                                String(format: String(localized: "settings.providers.installHelp"), descriptor.displayName),
                                systemImage: "arrow.up.right.square"
                            )
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(DS.Palette.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                    if showsSupport, !supported.isEmpty {
                        Text(String(format: String(localized: "settings.providers.supports"), supported))
                            .font(.system(size: 10))
                            .foregroundStyle(DS.Palette.textTertiary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    /// The command that signs in, as text to copy: TokenEater never signs in
    /// for anyone, it says what to run.
    private var loginRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("settings.providers.signIn.hint")
                .font(.system(size: 11))
                .foregroundStyle(DS.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            CommandBox(command: store.loginCommand)
                .frame(maxWidth: 320, alignment: .leading)
        }
    }

    /// The features this provider carries, fully or in part, in the Coverage
    /// table's order and words, as one list ("A, B and C").
    private var supportedFeatures: String {
        let names = ProviderCapability.allCases
            .filter { descriptor.supports($0) }
            .map(\.localizedName)
        return ListFormatter.localizedString(byJoining: names)
    }

    // MARK: - Actions

    private func check() {
        isTesting = true
        result = nil
        Task {
            store.handleAuthChange()
            result = await store.testConnection()
            isTesting = false
        }
    }

    private func reset() {
        isResetting = true
        result = nil
        Task {
            let outcome = await store.resetConnection(thresholds: themeStore.thresholds)
            isResetting = false
            result = outcome.success
                ? ConnectionTestResult(
                    success: true,
                    message: String(localized: "settings.providers.reset.done")
                )
                : outcome
        }
    }
}

extension ProviderStoreCard where Extra == EmptyView {
    init(store: ProviderUsageStore, lockedReason: String, showsSupport: Bool = true) {
        self.store = store
        self.lockedReason = lockedReason
        self.showsSupport = showsSupport
        self.extra = { EmptyView() }
        self.hasExtra = false
    }
}

/// What a provider's check or reset answered. Under the card rather than
/// inside it, so a card never changes height just because you pressed its
/// button.
struct ProviderResultLine: View {
    let message: String?
    let success: Bool

    var body: some View {
        if let message {
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(success ? .green : .orange)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, DS.Spacing.xs)
        }
    }
}

/// The last row of the provider list: track a tool TokenEater has no source
/// for, through a small file the user's own script fills. Drawn as an empty
/// slot (dashed, quiet) rather than a card, so it never reads as a provider
/// that is already there.
struct AddCustomSourceRow: View {
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Spacing.xs) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.05))
                        .frame(width: 26, height: 26)
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DS.Palette.textSecondary)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("settings.providers.custom.title")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DS.Palette.textPrimary)
                    Text("settings.providers.custom.subtitle")
                        .font(.system(size: 11))
                        .foregroundStyle(DS.Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: DS.Spacing.xs)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DS.Palette.textTertiary)
            }
            .padding(DS.Spacing.sm)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(Color.white.opacity(hovering ? 0.2 : 0.11))
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
