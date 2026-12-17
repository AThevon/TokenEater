import SwiftUI

/// Settings sub-section dedicated to notifications.
///
/// One row per event, one column per provider. The page used to be five cards
/// of Claude events grouped by theme, plus a sixth card holding every OpenAI
/// event in a heap, so the same setting lived in two different places
/// depending on the provider and the differences between them were invisible.
/// Rows and columns say it in one shape: what each event is, who supports it,
/// and what is on, with a dash where a provider genuinely has no such event.
///
/// It is the Coverage page's grid, applied to settings.
struct NotificationsSectionView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var accountsStore: AccountsStore
    @EnvironmentObject private var usageStore: UsageStore

    /// Follows the added accounts' stores, so the Sonnet row appears as soon
    /// as any of them reports that limit.
    @StateObject private var accountStores = UsageStoresObserver()

    @State private var notifTestCooldown = false

    /// Sonnet is a model-scoped weekly limit Anthropic no longer sends to most
    /// accounts. Its row only shows while at least one Claude account's
    /// response carries it: a switch for an alert that cannot fire is noise.
    private var anyAccountHasSonnet: Bool {
        usageStore.hasSonnet || accountsStore.runningExtraStores.contains { $0.hasSonnet }
    }

    /// Claude Ultra has no 5-hour window: the session rows keep their Claude
    /// switch only while some running account has one. The preference itself
    /// is never touched, so an account that has the window finds it as set.
    private var anyAccountHasSessionWindow: Bool {
        usageStore.hasSessionWindow || accountsStore.runningExtraStores.contains { $0.hasSessionWindow }
    }

    /// The providers whose dash on a session row means "not on your plan"
    /// rather than "no such event".
    private var sessionPlanless: Set<MetricProvider> {
        anyAccountHasSessionWindow ? [] : [.claude]
    }

    /// A session row's bindings: Claude's only while an account has the window.
    private func sessionBindings(
        claude: Binding<Bool>, codex: Binding<Bool>
    ) -> [MetricProvider: Binding<Bool>] {
        anyAccountHasSessionWindow ? [.claude: claude, .codex: codex] : [.codex: codex]
    }

    /// Wide enough for a mini switch plus breathing room, and identical in
    /// every card so the columns line up down the whole page.
    private let columnWidth: CGFloat = 58

    private var providers: [MetricProvider] { settingsStore.activeProviders }

    /// One provider needs no columns: the rows have a single switch and the
    /// page reads exactly as it did before modes existed.
    private var showsColumns: Bool { providers.count > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center) {
                sectionTitle(
                    String(localized: "sidebar.notifications"),
                    subtitle: String(localized: "sidebar.notifications.subtitle")
                )
                Spacer()
                ClickChip(
                    label: String(localized: settingsStore.notificationsEnabled
                                  ? "settings.notifications.master" : "settings.notifications.master.off"),
                    icon: settingsStore.notificationsEnabled ? "checkmark" : "bell.slash",
                    isActive: settingsStore.notificationsEnabled,
                    accent: DS.Palette.accentSettings,
                    style: .compact
                ) {
                    settingsStore.notificationsEnabled.toggle()
                }
            }

            authorizationCard
            if showsColumns { providerCard }
            if showsAccounts { accountsCard }
            usageCard
            pacingCard
            resetRemindersCard
            extraCreditsCard
            healthCard

            ResetSectionButton(
                confirmTitle: String(localized: "settings.notifications.reset.confirm"),
                onReset: resetToDefaults
            )
        }
        .padding(24)
        .task { await settingsStore.refreshNotificationStatus() }
        .followingAccountStores(accountStores, accounts: accountsStore, accountList: settingsStore.claudeAccounts)
    }

    private func resetToDefaults() {
        settingsStore.notificationsEnabled = true
        settingsStore.notification.claudeEnabled = true
        settingsStore.notifTrackFiveHour = true
        settingsStore.notifTrackWeekly = true
        settingsStore.notifTrackSonnet = false
        settingsStore.notifTrackFable = true
        settingsStore.notifSendRecovery = true
        settingsStore.notifPacingHot = true
        settingsStore.notifPacingWarning = false
        settingsStore.notifResetReminderSession = false
        settingsStore.notifResetReminderWeekly = false
        settingsStore.notifResetReminderSessionOffset = 15
        settingsStore.notifResetReminderWeeklyOffset = 60
        settingsStore.notifExtraCredits = true
        settingsStore.notifTokenExpired = true
        settingsStore.notifVendorDegraded = true
        settingsStore.notifVendorRestored = true
        settingsStore.notification.codexEnabled = true
        settingsStore.notification.codexTrackSession = true
        settingsStore.notification.codexTrackWeekly = true
        settingsStore.notification.codexWindowReset = true
        settingsStore.notification.codexResetReminderSession = false
        settingsStore.notification.codexResetReminderWeekly = false
        settingsStore.notification.codexTokenExpired = true
    }

    // MARK: - Provider columns

    /// The column header, and the only place a whole provider can be silenced.
    private var providerCard: some View {
        glassCard {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    cardLabel(String(localized: "settings.notifications.group.providers"))
                    Text(String(localized: "settings.notifications.group.providers.hint"))
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.4))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                ForEach(providers) { provider in
                    VStack(spacing: 6) {
                        HStack(spacing: 4) {
                            ProviderGlyph(provider: provider, size: 11)
                                .foregroundStyle(master(provider).wrappedValue
                                                 ? DS.Palette.textPrimary : DS.Palette.textTertiary)
                            Text(provider.displayName)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(master(provider).wrappedValue
                                                 ? DS.Palette.textSecondary : DS.Palette.textTertiary)
                        }
                        bareToggle(master(provider), label: provider.displayName)
                    }
                    .frame(width: columnWidth)
                }
            }
        }
    }

    private func master(_ provider: MetricProvider) -> Binding<Bool> {
        switch provider {
        case .claude: return $settingsStore.notification.claudeEnabled
        case .codex:  return $settingsStore.notification.codexEnabled
        // Only Claude and Codex have a notification sub-master; another
        // provider's column shows a switch that stays off.
        default:      return .constant(false)
        }
    }

    // MARK: - Claude accounts

    /// From two tracked accounts, paused ones included: one switch each, in
    /// the Claude column. Below that the page is the 6.0 page.
    private var showsAccounts: Bool {
        providers.contains(.claude) && accountsStore.tracksMultipleAccounts
    }

    /// The events, thresholds and offsets on this page are the same for every
    /// account; this card only says which accounts may alert at all.
    private var accountsCard: some View {
        glassCard {
            VStack(alignment: .leading, spacing: 10) {
                groupHeader(String(localized: "settings.notifications.group.accounts"),
                            String(localized: "settings.notifications.group.accounts.hint"))
                ForEach(accountsStore.records) { record in
                    HStack(alignment: .center, spacing: 10) {
                        AccountNotificationLabel(record: record)
                        Spacer(minLength: 8)
                        ForEach(providers) { provider in
                            accountCell(record, provider: provider)
                                .frame(width: showsColumns ? columnWidth : nil)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func accountCell(_ record: ClaudeAccountRecord, provider: MetricProvider) -> some View {
        if provider == .claude {
            let claudeOn = settingsStore.notification.claudeEnabled
            AccountNotificationToggle(record: record)
                .disabled(!claudeOn)
                .opacity(claudeOn ? 1 : 0.35)
        } else {
            // Another provider's column: nothing to say per Claude account.
            Color.clear.frame(height: 1)
        }
    }

    // MARK: - Rows

    /// One event, one cell per provider. A provider with no binding for the
    /// event gets a dash rather than a dead switch: the event does not exist
    /// there, which is a different thing from being turned off.
    @ViewBuilder
    private func eventRow(
        _ label: String,
        hint: String? = nil,
        planless: Set<MetricProvider> = [],
        _ bindings: [MetricProvider: Binding<Bool>]
    ) -> some View {
        if providers.contains(where: { bindings[$0] != nil }) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.system(size: 12))
                        .foregroundStyle(DS.Palette.textPrimary)
                    if let hint {
                        Text(hint)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.38))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                ForEach(providers) { provider in
                    cell(for: provider, binding: bindings[provider], planless: planless.contains(provider), label: label)
                        .frame(width: showsColumns ? columnWidth : nil)
                }
            }
        }
    }

    @ViewBuilder
    private func cell(for provider: MetricProvider, binding: Binding<Bool>?, planless: Bool = false, label: String) -> some View {
        if let binding {
            bareToggle(binding, label: label + ", " + provider.displayName)
                .disabled(!master(provider).wrappedValue)
                .opacity(master(provider).wrappedValue ? 1 : 0.35)
        } else {
            Text(verbatim: "\u{2013}")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.16))
                .help(planless
                      ? String(format: String(localized: "editor.unavailable.noSessionWindow"),
                               usageStore.planType == .ultra ? "Ultra" : provider.displayName)
                      : String(format: String(localized: "settings.notifications.unsupported"),
                               provider.displayName))
        }
    }

    /// A setting that is deliberately one setting for every provider. It gets
    /// the mark rather than a duplicated switch per column, because splitting
    /// it would be inventing a preference nobody asked for.
    private func sharedRow(_ label: String, hint: String? = nil, _ binding: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(label)
                        .font(.system(size: 12))
                        .foregroundStyle(DS.Palette.textPrimary)
                    // Next to its name: under a provider's column it read as
                    // that provider's setting.
                    if showsColumns { sharedMark }
                }
                if let hint {
                    Text(hint)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.38))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            // One switch for every column, centred across them.
            bareToggle(binding, label: label)
                .frame(width: showsColumns ? columnWidth * CGFloat(providers.count) + 10 * CGFloat(providers.count - 1) : nil)
        }
    }

    private var sharedMark: some View {
        Text(String(localized: "settings.notifications.shared"))
            .font(.system(size: 8, weight: .heavy))
            .tracking(0.6)
            .foregroundStyle(.white.opacity(0.35))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.white.opacity(0.05)))
            .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
            .help(String(localized: "settings.notifications.shared.hint"))
    }

    private func bareToggle(_ binding: Binding<Bool>, label: String) -> some View {
        Toggle(label, isOn: binding)
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
    }

    private func groupHeader(_ title: String, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            cardLabel(title)
            Text(hint)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.4))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Authorization

    private var authorizationCard: some View {
        glassCard {
            VStack(alignment: .leading, spacing: 10) {
                cardLabel(String(localized: "settings.notifications.status"))
                HStack {
                    statusLabel
                    Spacer()
                    if settingsStore.notificationStatus == .denied {
                        Button(String(localized: "settings.notifications.open")) {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings")!)
                        }
                        .font(.system(size: 11))
                        .buttonStyle(.plain)
                        .foregroundStyle(.blue)
                    } else if settingsStore.notificationStatus != .authorized {
                        Button(String(localized: "settings.notifications.enable")) {
                            settingsStore.requestNotificationPermission()
                            Task {
                                try? await Task.sleep(for: .seconds(1))
                                await settingsStore.refreshNotificationStatus()
                            }
                        }
                        .font(.system(size: 11))
                        .buttonStyle(.plain)
                        .foregroundStyle(.blue)
                    }
                    Button(String(localized: "settings.notifications.test")) {
                        sendTests()
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.plain)
                    .foregroundStyle(.blue)
                    .disabled(notifTestCooldown)
                    .help(String(localized: "settings.notifications.test.hint"))
                }
            }
        }
    }

    /// One test per tracked provider, so the banner shows the subtitle and the
    /// grouping the real alerts will use rather than an anonymous sample.
    private func sendTests() {
        if settingsStore.notificationStatus != .authorized {
            settingsStore.requestNotificationPermission()
        }
        if providers.isEmpty {
            settingsStore.sendTestNotification()
        } else {
            for provider in providers {
                // Several running Claude accounts: one test each, named and
                // threaded like that account's real alerts.
                if provider == .claude, accountsStore.showsAccountMarkers {
                    for id in accountsStore.activeAccountIDs {
                        settingsStore.sendTestNotification(forClaudeAccount: accountsStore.notificationScope(for: id))
                    }
                } else {
                    settingsStore.sendTestNotification(for: provider)
                }
            }
        }
        notifTestCooldown = true
        Task {
            try? await Task.sleep(for: .seconds(3))
            notifTestCooldown = false
            await settingsStore.refreshNotificationStatus()
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch settingsStore.notificationStatus {
        case .authorized:
            Label(String(localized: "settings.notifications.on"), systemImage: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.green)
        case .denied:
            Label(String(localized: "settings.notifications.off"), systemImage: "xmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.red)
        default:
            Label(String(localized: "settings.notifications.unknown"), systemImage: "questionmark.circle")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.5))
        }
    }

    // MARK: - Usage thresholds

    private var usageCard: some View {
        glassCard {
            VStack(alignment: .leading, spacing: 10) {
                groupHeader(String(localized: "settings.notifications.group.usage"),
                            String(localized: "settings.notifications.group.usage.hint"))
                eventRow(String(localized: "settings.notifications.row.session"),
                         planless: sessionPlanless,
                         sessionBindings(
                            claude: $settingsStore.notification.trackFiveHour,
                            codex: $settingsStore.notification.codexTrackSession
                         ))
                eventRow(String(localized: "settings.notifications.row.weekly"), [
                    .claude: $settingsStore.notification.trackWeekly,
                    .codex: $settingsStore.notification.codexTrackWeekly,
                ])
                if anyAccountHasSonnet {
                    eventRow(String(localized: "settings.notifications.row.sonnet"), [
                        .claude: $settingsStore.notification.trackSonnet,
                    ])
                }
                eventRow(String(localized: "settings.notifications.row.fable"), [
                    .claude: $settingsStore.notification.trackFable,
                ])
                Divider().padding(.vertical, 2)
                // Two mechanisms, one meaning. Claude fires its recovery alert
                // only once the window has genuinely rolled over, which is the
                // same event OpenAI's window-reset detector reports, so they
                // belong on one row rather than in two different cards.
                eventRow(String(localized: "settings.notifications.row.recovery"),
                         hint: String(localized: "settings.notifications.row.recovery.hint"), [
                    .claude: $settingsStore.notification.sendRecovery,
                    .codex: $settingsStore.notification.codexWindowReset,
                ])
            }
        }
    }

    // MARK: - Pacing

    private var pacingCard: some View {
        glassCard {
            VStack(alignment: .leading, spacing: 10) {
                groupHeader(String(localized: "settings.notifications.group.pacing"),
                            String(localized: "settings.notifications.group.pacing.hint"))
                sharedRow(String(localized: "settings.notifications.pacing.hot"),
                          $settingsStore.notification.pacingHot)
                sharedRow(String(localized: "settings.notifications.pacing.warning"),
                          $settingsStore.notification.pacingWarning)
            }
        }
    }

    // MARK: - Reset reminders

    private var resetRemindersCard: some View {
        glassCard {
            VStack(alignment: .leading, spacing: 10) {
                groupHeader(String(localized: "settings.notifications.group.reset"),
                            String(localized: "settings.notifications.group.reset.hint"))
                eventRow(String(localized: "settings.notifications.reset.session"),
                         planless: sessionPlanless,
                         sessionBindings(
                            claude: $settingsStore.notification.resetReminderSession,
                            codex: $settingsStore.notification.codexResetReminderSession
                         ))
                // Its picker goes with the row: with Codex off and no session
                // window on any Claude account, neither is drawn.
                if anyAccountHasSessionWindow || providers.contains(.codex) {
                    reminderOffsetPicker(
                        selection: $settingsStore.notification.resetReminderSessionOffset,
                        options: [5, 10, 15, 30, 60],
                        enabled: (anyAccountHasSessionWindow && settingsStore.notification.resetReminderSession)
                            || settingsStore.notification.codexResetReminderSession
                    )
                }
                eventRow(String(localized: "settings.notifications.reset.weekly"), [
                    .claude: $settingsStore.notification.resetReminderWeekly,
                    .codex: $settingsStore.notification.codexResetReminderWeekly,
                ])
                reminderOffsetPicker(
                    selection: $settingsStore.notification.resetReminderWeeklyOffset,
                    options: [30, 60, 120, 180, 360],
                    enabled: settingsStore.notification.resetReminderWeekly
                        || settingsStore.notification.codexResetReminderWeekly
                )
            }
        }
    }

    @ViewBuilder
    private func reminderOffsetPicker(selection: Binding<Int>, options: [Int], enabled: Bool) -> some View {
        HStack(spacing: 6) {
            Text(String(localized: "settings.notifications.reset.offset.label"))
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(enabled ? 0.6 : 0.25))
            Spacer()
            if showsColumns { sharedMark }
            DSMenu(
                selection: selection,
                options: options,
                label: formatOffsetMinutes,
                enabled: enabled
            )
        }
        .padding(.leading, 12)
    }

    private func formatOffsetMinutes(_ minutes: Int) -> String {
        if minutes >= 60, minutes % 60 == 0 {
            let hours = minutes / 60
            return String(format: String(localized: "settings.notifications.reset.offset.hours"), hours)
        }
        return String(format: String(localized: "settings.notifications.reset.offset.minutes"), minutes)
    }

    // MARK: - Extra credits

    @ViewBuilder
    private var extraCreditsCard: some View {
        if providers.contains(.claude) {
            glassCard {
                VStack(alignment: .leading, spacing: 10) {
                    groupHeader(String(localized: "settings.notifications.group.extra"),
                                String(localized: "settings.notifications.group.extra.hint"))
                    eventRow(String(localized: "settings.notifications.extra"), [
                        .claude: $settingsStore.notification.extraCredits,
                    ])
                }
            }
        }
    }

    // MARK: - Health

    private var healthCard: some View {
        glassCard {
            VStack(alignment: .leading, spacing: 10) {
                groupHeader(String(localized: "settings.notifications.group.health"),
                            String(localized: "settings.notifications.group.health.hint"))
                eventRow(String(localized: "settings.notifications.row.credentials"), [
                    .claude: $settingsStore.notification.tokenExpired,
                    .codex: $settingsStore.notification.codexTokenExpired,
                ])
                eventRow(String(localized: "settings.notifications.status.degraded"), [
                    .claude: $settingsStore.notification.vendorDegraded,
                ])
                eventRow(String(localized: "settings.notifications.status.restored"), [
                    .claude: $settingsStore.notification.vendorRestored,
                ])
            }
        }
    }
}

/// A tracked account's mark and full name, with its pause state, at the head
/// of its row in the notifications accounts card.
private struct AccountNotificationLabel: View {
    let record: ClaudeAccountRecord

    var body: some View {
        HStack(spacing: 7) {
            AccountDot(colorHex: record.colorHex, size: 8)
            Text(record.name)
                .font(.system(size: 12))
                .foregroundStyle(record.isPaused ? DS.Palette.textTertiary : DS.Palette.textPrimary)
                .lineLimit(1)
            if record.id.isMain {
                Text(String(localized: "accounts.row.main"))
                    .font(.system(size: 10))
                    .foregroundStyle(DS.Palette.textTertiary)
            }
            if record.isPaused {
                Text(String(localized: "accounts.health.paused"))
                    .font(.system(size: 10))
                    .foregroundStyle(DS.Palette.textTertiary)
            }
        }
        .help(record.name)
    }
}

/// One account's alerts switch. It keeps a local copy of the record's value
/// and writes it back through `AccountsStore.update`, rather than binding to
/// the store, so no hand-rolled `Binding` is needed.
private struct AccountNotificationToggle: View {
    let record: ClaudeAccountRecord

    @EnvironmentObject private var accountsStore: AccountsStore
    @State private var isOn = true

    var body: some View {
        Toggle(record.name, isOn: $isOn)
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
            .help(String(format: String(localized: "settings.notifications.account.help"), record.name))
            .onAppear { isOn = record.notificationsEnabled }
            .onChange(of: record.notificationsEnabled) { _, enabled in isOn = enabled }
            .onChange(of: isOn) { _, enabled in
                guard enabled != record.notificationsEnabled else { return }
                accountsStore.update(record.id) { $0.notificationsEnabled = enabled }
            }
    }
}
