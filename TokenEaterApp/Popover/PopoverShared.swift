import SwiftUI

// MARK: - Shared color helpers
//
// The popover layouts need the same gauge/pacing colours everywhere, so we
// centralise the lookups here instead of duplicating them in every layout.

@MainActor
enum PopoverColors {
    static func gauge(pct: Int, resetDate: Date?, windowDuration: TimeInterval, theme: ThemeStore, settings: SettingsStore) -> Color {
        GaugeColorResolver.color(
            mode: GaugeColorResolver.mode(smartColorEnabled: settings.smartColorEnabled, windowDuration: windowDuration),
            utilization: pct,
            resetDate: resetDate,
            windowDuration: windowDuration,
            theme: theme.current,
            thresholds: theme.thresholds,
            pacingMargin: Double(settings.pacingMargin),
            profile: settings.smartColorProfile
        )
    }

    static func gaugeGradient(pct: Int, resetDate: Date?, windowDuration: TimeInterval, theme: ThemeStore, settings: SettingsStore) -> LinearGradient {
        GaugeColorResolver.gradient(
            mode: GaugeColorResolver.mode(smartColorEnabled: settings.smartColorEnabled, windowDuration: windowDuration),
            utilization: pct,
            resetDate: resetDate,
            windowDuration: windowDuration,
            theme: theme.current,
            thresholds: theme.thresholds,
            pacingMargin: Double(settings.pacingMargin),
            profile: settings.smartColorProfile,
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    /// Colour of an amount with no scale (Extra Credits with no monthly
    /// limit): neutral while nothing is spent, the theme's warning gauge
    /// colour once something is, like the dashboard card and the widgets.
    static func unscaled(hasSpend: Bool, theme: ThemeStore) -> Color {
        theme.current.uncappedSpendColor(
            hasSpend: hasSpend, thresholds: theme.thresholds, neutral: PopoverCellPalette.unscaled
        )
    }

    static func zone(_ zone: PacingZone, theme: ThemeStore) -> Color {
        theme.current.pacingColor(for: zone)
    }

    static func zoneGradient(_ zone: PacingZone, theme: ThemeStore) -> LinearGradient {
        theme.current.pacingGradient(for: zone, startPoint: .leading, endPoint: .trailing)
    }
}

// The fixed header (plan badge + refresh button) that used to live here is
// composition v2 elements now -> `PlanBadgeCell` / `PopoverRefreshButtonCell`
// in `PopoverCells.swift`, migrated by `PopoverChromeMigrator`.

// MARK: - Error banner

struct PopoverErrorBanner: View {
    @EnvironmentObject private var usageStore: UsageStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var accountsStore: AccountsStore

    /// The account this banner speaks for, once several run: the banner sits
    /// above every account's section, so it says whose problem it is.
    private var namedAccount: ClaudeAccountSummary? {
        guard settingsStore.showsAccountMarkers,
              let record = accountsStore.records.first(where: { accountsStore.usageStore(for: $0.id) === usageStore })
        else { return nil }
        return settingsStore.claudeAccount(record.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let account = namedAccount {
                HStack(spacing: 5) {
                    AccountDot(colorHex: account.colorHex, size: 7)
                    Text(account.name)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                        .help(account.name)
                }
            } else if settingsStore.activeProviderMode == .all, settingsStore.activeProviders.count > 1 {
                // Codex's numbers sit in the same popover: say whose problem
                // this is, as Codex's own banner does.
                HStack(spacing: 5) {
                    ProviderGlyph(provider: .claude, size: 9)
                    Text(MetricProvider.claude.displayName)
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.75))
            }
            switch usageStore.errorState {
            case .tokenUnavailable:
                if let since = usageStore.loginExpiredSince {
                    loginExpiredContent(since: since)
                } else if usageStore.isAwaitingRefresh {
                    waitingContent
                } else {
                    expiredContent
                }
            case .rateLimited:
                rateLimitedContent
            case .networkError:
                networkErrorContent
            case .none:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    /// Deliberately discreet single-line banner (#160): a soft warning glyph, a
    /// short label, and one subtle inline action. No long hint sentence and no
    /// diagnostic button: re-auth is a one-tap recovery, not a debug surface.
    @ViewBuilder private var expiredContent: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(red: 0.97, green: 0.44, blue: 0.44))
            Text(String(localized: "error.banner.reauth"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
            Spacer(minLength: 8)
            Button {
                Task { await usageStore.reauthenticate() }
            } label: {
                Text(String(localized: "error.banner.reauth.button"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    /// Calm counterpart to `expiredContent` (#218): when the token has merely
    /// expired while we still have a snapshot, this is routine (Claude Code
    /// refreshes it on its next run), so show a soft "waiting" line with the
    /// last-updated time instead of a red re-auth warning. No action button:
    /// there's nothing broken to fix, it recovers on its own.
    @ViewBuilder private var waitingContent: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "error.banner.waiting"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                if let last = usageStore.lastUpdate {
                    Text(String(format: String(localized: "error.banner.lastupdate"),
                                last.formatted(.relative(presentation: .named))))
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
            Spacer(minLength: 8)
        }
    }

    /// What `waitingContent` turns into once the login has been expired for
    /// over an hour (#268): nothing is renewing it, so say when it expired,
    /// that TokenEater only reads it, and the one thing that renews it.
    /// "Retry now" re-reads every source, which picks the login up as soon
    /// as Claude Code has run.
    @ViewBuilder private func loginExpiredContent(since: Date) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(String(format: String(localized: "error.login.expired"),
                            since.formatted(.relative(presentation: .named))))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                Text(usageStore.loginExpiredHint)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
                // The numbers above stay on screen, dimmed: say how old they are.
                if let last = usageStore.lastUpdate {
                    Text(String(format: String(localized: "error.banner.lastupdate"),
                                last.formatted(.relative(presentation: .named))))
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
        }
        HStack(spacing: 6) {
            primaryActionButton(
                title: String(localized: "error.banner.retry.button"),
                disabled: usageStore.isLoading
            ) {
                usageStore.handleTokenChange()
                Task { await usageStore.refresh(force: true) }
            }
            CopyDiagnosticButton()
        }
        .padding(.top, 2)
    }

    @ViewBuilder private var rateLimitedContent: some View {
        Label(String(localized: "error.banner.apiunavailable"), systemImage: "icloud.slash")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.orange)
        Text(String(localized: "error.banner.apiunavailable.hint"))
            .font(.system(size: 10))
            .foregroundStyle(.white.opacity(0.5))
        if let last = usageStore.lastUpdate {
            Text(String(format: String(localized: "error.banner.lastupdate"),
                        last.formatted(.relative(presentation: .named))))
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
        }
        HStack(spacing: 6) {
            primaryActionButton(
                title: String(localized: "error.banner.retry.button"),
                disabled: usageStore.isLoading
            ) {
                usageStore.handleTokenChange()
                Task { await usageStore.refresh(force: true) }
            }
            CopyDiagnosticButton()
            Button {
                if let url = URL(string: "https://github.com/anthropics/claude-code/issues/31637") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 9))
                    Text(String(localized: "error.banner.apiunavailable.learnmore"))
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.6))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.06))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 2)
    }

    @ViewBuilder private var networkErrorContent: some View {
        Label(String(localized: "error.network.generic"), systemImage: "wifi.slash")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.orange)
        HStack(spacing: 6) {
            primaryActionButton(
                title: String(localized: "error.banner.retry.button"),
                disabled: usageStore.isLoading
            ) {
                Task { await usageStore.refresh(force: true) }
            }
            CopyDiagnosticButton()
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func primaryActionButton(
        title: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.orange.opacity(0.3))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

/// Codex's counterpart of `PopoverErrorBanner`. Without it a Codex that
/// stopped answering said nothing at all in the popover.
struct PopoverCodexErrorBanner: View {
    @EnvironmentObject private var codexStore: CodexUsageStore

    /// The login stopped answering less than an hour ago, over numbers still
    /// on screen: the ordinary wait for Codex's next run, not an alarm.
    private var isCalm: Bool { codexStore.isAwaitingRefresh && codexStore.lastNumbersDate == nil }

    private var message: String {
        switch codexStore.errorState {
        case .tokenUnavailable:
            return isCalm ? String(localized: "codex.banner.waiting") : codexStore.connectionStatus
        case .rateLimited: return String(localized: "codex.error.rateLimited")
        case .networkError: return String(localized: "codex.error.network")
        case .none: return ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ProviderGlyph(provider: .codex, size: 10)
                    .foregroundStyle(.white.opacity(0.75))
                Text(message)
                    .font(.system(size: 11, weight: isCalm ? .medium : .semibold))
                    .foregroundStyle(isCalm ? .white.opacity(0.7) : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let last = codexStore.lastUpdate {
                Text(String(format: String(localized: "error.banner.lastupdate"),
                            last.formatted(.relative(presentation: .named))))
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.55))
            }
            if !isCalm {
                HStack(spacing: 6) {
                    Button {
                        codexStore.handleAuthChange()
                        Task { await codexStore.refresh(force: true) }
                    } label: {
                        Text(String(localized: "error.banner.retry.button"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.orange.opacity(0.3))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(codexStore.isLoading)
                    CopyDiagnosticButton()
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }
}

/// The banner of any provider but Claude and Codex, built from its
/// descriptor: the same card, words and actions as Codex's, with the
/// provider's own name, mark and sign-in command. Codex keeps its own banner,
/// whose wording reads Codex's login states.
struct PopoverProviderErrorBanner: View {
    @ObservedObject var store: ProviderUsageStore

    private var name: String { store.descriptor.id.displayName }

    /// The login stopped answering less than an hour ago, over numbers still
    /// on screen: the ordinary wait for the provider's next run, not an alarm.
    private var isCalm: Bool { store.isAwaitingRefresh && store.lastNumbersDate == nil }

    private var message: String {
        switch store.errorState {
        case .tokenUnavailable:
            if isCalm { return String(format: String(localized: "popover.provider.waiting"), name) }
            return loginMessage
        case .rateLimited: return String(format: String(localized: "popover.provider.rateLimited"), name)
        case .networkError:
            if let problem = store.sourceProblem {
                return String(format: String(localized: "popover.provider.problem"), name, problem)
            }
            return String(format: String(localized: "popover.provider.network"), name)
        case .none: return ""
        }
    }

    /// What is wrong with the login, and the command that fixes it.
    private var loginMessage: String {
        let command = store.descriptor.setup.loginCommand
        switch store.auth {
        case .notInstalled:
            return String(format: String(localized: "popover.provider.notInstalled"), name)
        case .untrackableLogin:
            return String(format: String(localized: "popover.provider.untrackable"), name)
        case .noCredentials:
            return String(format: String(localized: "popover.provider.noLogin"), name, command)
        case .signedIn:
            return String(format: String(localized: "popover.provider.expired"), name, command)
        }
    }

    var body: some View {
        if store.hasError {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    ProviderGlyph(provider: store.descriptor.id, size: 10)
                        .foregroundStyle(.white.opacity(0.75))
                    Text(message)
                        .font(.system(size: 11, weight: isCalm ? .medium : .semibold))
                        .foregroundStyle(isCalm ? .white.opacity(0.7) : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let last = store.lastUpdate {
                    Text(String(format: String(localized: "error.banner.lastupdate"),
                                last.formatted(.relative(presentation: .named))))
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.55))
                }
                if !isCalm {
                    HStack(spacing: 6) {
                        Button {
                            store.handleAuthChange()
                            Task { await store.refresh(force: true) }
                        } label: {
                            Text(String(localized: "error.banner.retry.button"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(.orange.opacity(0.3))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isLoading)
                        CopyDiagnosticButton()
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.white.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }
}

/// Secondary action that copies a Markdown diagnostic report to the clipboard.
/// Appears next to the primary action in `PopoverErrorBanner` for every error
/// state, so users can paste raw debug context into GitHub issues.
struct CopyDiagnosticButton: View {
    @EnvironmentObject private var codexStore: CodexUsageStore
    @EnvironmentObject private var settingsStore: SettingsStore
    /// The report always describes the main account first, whatever account
    /// a surrounding view has put in the environment's `UsageStore`.
    @EnvironmentObject private var accountsStore: AccountsStore
    @State private var copied = false

    var body: some View {
        Button {
            let report = DiagnosticReporter.makeReport(
                usageStore: accountsStore.mainStore,
                settingsStore: settingsStore,
                codexStore: codexStore,
                accounts: accountsStore
            )
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(report, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.clipboard")
                    .font(.system(size: 9))
                Text(copied
                     ? String(localized: "error.banner.diagnostic.copied")
                     : String(localized: "error.banner.diagnostic.button"))
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.08))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Watchers toggle

struct PopoverWatchersToggle: View {
    @EnvironmentObject private var settingsStore: SettingsStore

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                settingsStore.overlayEnabled.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: settingsStore.overlayEnabled ? "eye.fill" : "eye.slash")
                    .font(.system(size: 11))
                    .foregroundStyle(settingsStore.overlayEnabled ? .blue : .white.opacity(0.25))
                    .frame(width: 18)
                Text(String(localized: "sidebar.agentWatchers"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
                Circle()
                    .fill(settingsStore.overlayEnabled ? .blue : .white.opacity(0.12))
                    .frame(width: 6, height: 6)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(settingsStore.overlayEnabled ? .blue.opacity(0.08) : .white.opacity(0.03))
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Updated timestamp

struct PopoverTimestamp: View {
    @EnvironmentObject private var usageStore: UsageStore
    @EnvironmentObject private var providersStore: ProvidersStore
    @EnvironmentObject private var settingsStore: SettingsStore
    /// Follows every other provider's last fetch.
    @StateObject private var providerStores = PopoverProviderStoresObserver()

    /// When the numbers on screen were fetched: the mode's provider's, and
    /// the oldest of them while the popover shows several, so the line never
    /// makes one look fresher than it is.
    private var lastUpdate: Date? {
        let shown = settingsStore.activeProviders.filter { settingsStore.activeProviderMode.shows($0) }
        return shown.compactMap { provider in
            provider == .claude ? usageStore.lastUpdate : providersStore.store(for: provider)?.lastUpdate
        }.min()
    }

    @State private var lastUpdateText = ""
    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        // Always render. If we never refreshed, show "never" placeholder so
        // the block is visible and testable from the editor.
        Text(displayText)
            .font(.system(size: 10))
            .foregroundStyle(.white.opacity(0.3))
            .frame(maxWidth: .infinity)
            .onAppear { refreshText() }
            .onReceive(timer) { _ in refreshText() }
            .onChange(of: lastUpdate) { _, _ in refreshText() }
            .followingProviderStores(providerStores, providers: providersStore)
    }

    private var displayText: String {
        let text = lastUpdateText.isEmpty
            ? String(localized: "menubar.updated.never")
            : lastUpdateText
        return String(format: String(localized: "menubar.updated"), text)
    }

    private func refreshText() {
        lastUpdateText = lastUpdate?.formatted(.relative(presentation: .named)) ?? ""
    }
}

// MARK: - Footer buttons (Open TokenEater + Quit)

struct PopoverOpenButton: View {
    var body: some View {
        Button {
            NotificationCenter.default.post(name: .openDashboard, object: nil)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "diamond.fill")
                    .font(.system(size: 8))
                Text(String(localized: "popover.cell.open"))
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.8))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(.white.opacity(0.12))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }
}

struct PopoverQuitButton: View {
    var body: some View {
        Button {
            NSApplication.shared.terminate(nil)
        } label: {
            Text(String(localized: "menubar.quit"))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Pacing row (Classic variant)

struct PopoverPacingRow: View {
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var settingsStore: SettingsStore

    let label: String
    let pacing: PacingResult
    var showWorkweekBadge: Bool = false

    var body: some View {
        let sign = pacing.delta >= 0 ? "+" : ""
        let schedule = settingsStore.pacingSchedule
        let offRanges: [ClosedRange<Double>] = (showWorkweekBadge && schedule.isActive)
            ? (pacing.resetDate.map { schedule.offDayRanges(resetDate: $0) } ?? [])
            : []
        let nowInOffDay = showWorkweekBadge && schedule.isOffDay(Date())
        // Calendar-time position for the "now" marker so it aligns with the
        // off-day hatch (#194). nil keeps the active-time expected position.
        let markerFraction: Double? = (showWorkweekBadge && schedule.isActive)
            ? pacing.resetDate.map { schedule.nowFraction(resetDate: $0) }
            : nil
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.4))
                if showWorkweekBadge {
                    WorkweekBadge(schedule: settingsStore.pacingSchedule, tint: .white.opacity(0.4))
                }
            }

            HStack(spacing: 10) {
                PacingBar(
                    actual: pacing.actualUsage,
                    expected: pacing.expectedUsage,
                    zone: pacing.zone,
                    gradient: PopoverColors.zoneGradient(pacing.zone, theme: themeStore),
                    compact: true,
                    offDayRanges: offRanges,
                    nowInOffDay: nowInOffDay,
                    markerFraction: markerFraction
                )
                .frame(maxWidth: .infinity)

                GlowText(
                    "\(sign)\(Int(pacing.delta))%",
                    font: .system(size: 12, weight: .black, design: .rounded),
                    color: PopoverColors.zone(pacing.zone, theme: themeStore),
                    glowRadius: 2
                )
                .frame(width: 48, alignment: .trailing)
            }
        }
    }
}

// The ring / chip / arc metric views that used to live here moved to
// `PopoverCells.swift` as width-aware cells of the composable grid.
