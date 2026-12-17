import SwiftUI

/// Providers: who TokenEater watches, and what each one actually brings.
///
/// One card per provider, then the app-level action, then the coverage matrix.
/// The two halves belong together: turning OpenAI on is the moment the
/// question "so what do I get" becomes live, and answering it three screens
/// away in a help page is how the app ended up feeling like it did something
/// different depending on the provider without ever saying so.
/// The provider cards on their own, for hosts that bring their own framing:
/// the what's-new step, which already explains itself above them and may
/// only need Claude's card.
struct ProvidersSectionProviders: View {
    var showsCodex: Bool = true

    var body: some View {
        ProvidersSectionView(showsCoverage: false, showsCodex: showsCodex, isSettingsPage: false)
    }
}

struct ProvidersSectionView: View {
    /// Settings shows the matrix under the cards; the what's-new step has its
    /// own pane for it and would be repeating itself.
    var showsCoverage: Bool = true
    /// The 6.1 what's-new step is about Claude accounts; Codex's card there
    /// would be a second subject on a screen that has one.
    var showsCodex: Bool = true
    /// The Settings page: the title, subtitle and margins every other
    /// settings page has, so switching tabs no longer makes the page jump.
    var isSettingsPage: Bool = true

    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var usageStore: UsageStore
    @EnvironmentObject private var codexStore: CodexUsageStore
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var accountsStore: AccountsStore

    @State private var isRedetecting = false
    @State private var claudeMessage: String?
    @State private var claudeSucceeded = false
    @State private var isTestingCodex = false
    @State private var codexResult: ConnectionTestResult?
    @State private var isResettingClaude = false
    @State private var isResettingCodex = false
    @State private var showsAddAccount = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            if isSettingsPage {
                sectionTitle(
                    String(localized: "sidebar.providers"),
                    subtitle: String(localized: "sidebar.providers.subtitle")
                )
            }
            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                if !isSettingsPage {
                    cardLabel(String(localized: "settings.providers.title"))
                }

                ProviderCard(
                    provider: .claude,
                    name: "Claude",
                    isEnabled: settingsStore.claudeEnabled,
                    isLive: settingsStore.claudeEnabled && usageStore.hasConfig && usageStore.errorState == .none,
                    status: claudeStatus,
                    lockedReason: lockedReason(for: .claude),
                    enabled: $settingsStore.claudeEnabled
                ) {
                    claudeActions
                } footer: {
                    claudeAccountsFooter
                }
                resultLine(claudeMessage, success: claudeSucceeded)
                if usageStore.errorState == .rateLimited, !tracksSeveralAccounts {
                    Label {
                        Text("error.banner.apiunavailable.settings").font(.system(size: 11))
                    } icon: {
                        Image(systemName: "icloud.slash").font(.system(size: 10))
                    }
                    .foregroundStyle(.orange.opacity(0.8))
                    .padding(.horizontal, DS.Spacing.xs)
                }

                if showsCodex {
                    ProviderCard(
                        provider: .codex,
                        name: "OpenAI Codex",
                        isEnabled: settingsStore.codexEnabled,
                        isLive: settingsStore.codexEnabled
                            && codexStore.authState.isTrackable
                            && !codexStore.authState.isExpired(),
                        status: codexStore.connectionStatus,
                        lockedReason: lockedReason(for: .codex),
                        enabled: $settingsStore.codexEnabled
                    ) {
                        codexActions
                    }
                    resultLine(codexResult?.message, success: codexResult?.success ?? false)
                }

                // App-level, not provider-level: it reports on the whole
                // install, and sitting inside one provider's card implied it
                // only covered that one.
                HStack {
                    Spacer()
                    CopyDiagnosticButton()
                }
                .padding(.top, DS.Spacing.xxs)
            }

            if showsCoverage {
                VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                    Text("coverage.subtitle")
                        .font(.system(size: 12))
                        .foregroundStyle(DS.Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    CoverageMatrixView()
                }
                .padding(DS.Spacing.md)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.card)
                        .fill(DS.Palette.bgElevated.opacity(0.55))
                        .overlay(
                            RoundedRectangle(cornerRadius: DS.Radius.card)
                                .stroke(DS.Palette.glassBorderLo, lineWidth: 1)
                        )
                )
            }
        }
        .padding(isSettingsPage ? 24 : 0)
        .sheet(isPresented: $showsAddAccount) {
            AddClaudeAccountSheet(isPresented: $showsAddAccount)
        }
    }

    // MARK: - Claude accounts

    /// What the Claude card holds beyond its connection: the accounts, and
    /// the way to track one more. With a single account the card is the one
    /// it always was, plus this one quiet line.
    @ViewBuilder
    private var claudeAccountsFooter: some View {
        if tracksSeveralAccounts {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                ForEach(accountsStore.records) { record in
                    if let store = accountsStore.usageStore(for: record.id) {
                        if record.id.isMain {
                            ClaudeAccountRow(record: record, store: store) {
                                // The folder can change here, and the login
                                // facts say which login it reads, like the
                                // added accounts' rows.
                                VStack(alignment: .leading, spacing: 3) {
                                    MainConfigDirRow()
                                    AccountLoginFacts(store: store)
                                }
                            }
                        } else {
                            ClaudeAccountRow(record: record, store: store)
                        }
                    }
                }
                addAccountLink
                    .padding(.top, 2)
            }
            .padding(.top, 4)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                MainConfigDirRow()
                addAccountLink
            }
            .padding(.top, 2)
        }
    }

    /// From two accounts each one gets its own row, with its own actions;
    /// the card itself only says how many there are.
    private var tracksSeveralAccounts: Bool { accountsStore.records.count >= 2 }

    private var addAccountLink: some View {
        Button {
            showsAddAccount = true
        } label: {
            Label(String(localized: "accounts.add.link"), systemImage: "plus.circle")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(DS.Palette.textSecondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "accounts.add.link.hint"))
    }

    // MARK: - Per-provider actions

    /// One label for both. "Re-detect" and "Test connection" described two
    /// implementations of the same promise: check this provider is working.
    /// Two words for one idea is how a settings screen stops looking designed.
    @ViewBuilder
    private var claudeActions: some View {
        if !tracksSeveralAccounts {
            HStack(spacing: 6) {
                resetButton(isRunning: isResettingClaude, action: resetClaude)
                checkButton(isRunning: isRedetecting, action: redetectClaude)
            }
        }
    }

    @ViewBuilder
    private var codexActions: some View {
        HStack(spacing: 6) {
            resetButton(isRunning: isResettingCodex, action: resetCodex)
            checkButton(isRunning: isTestingCodex, action: testCodex)
        }
    }

    private func resetButton(isRunning: Bool, action: @escaping () -> Void) -> some View {
        providerResetButton(isRunning: isRunning, action: action)
    }

    private func checkButton(isRunning: Bool, action: @escaping () -> Void) -> some View {
        providerCheckButton(isRunning: isRunning, action: action)
    }

    /// Results sit under the card rather than inside it, so a card never
    /// changes height just because you pressed its button.
    @ViewBuilder
    private func resultLine(_ message: String?, success: Bool) -> some View {
        if let message {
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(success ? .green : .orange)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, DS.Spacing.xs)
        }
    }

    // MARK: - State

    /// The last provider on cannot be turned off: with none left there is
    /// nothing to show. The switch is disabled rather than hidden, so the
    /// control stays where the eye expects it, and the reason is said inside
    /// that provider's own card instead of floating under both.
    private func lockedReason(for provider: MetricProvider) -> String {
        settingsStore.activeProviders == [provider]
            ? String(localized: "settings.providers.lastOne")
            : ""
    }

    private var claudeStatus: String {
        if tracksSeveralAccounts {
            let paused = accountsStore.records.filter(\.isPaused).count
            var status = String(format: String(localized: "accounts.card.count"), accountsStore.records.count)
            if paused > 0 {
                status += " · " + String(format: String(localized: "accounts.card.paused"), paused)
            }
            return status
        }
        if usageStore.errorState == .tokenUnavailable {
            // A custom main folder (#294) with no usable login is not "no
            // Claude Code": say what the folder lacks instead.
            if accountsStore.mainRecord.configDir != nil {
                return usageStore.tokenDiagnostic.source == nil
                    ? String(localized: "accounts.status.noLogin")
                    : String(localized: "accounts.status.expired")
            }
            return String(localized: "codex.status.notInstalled.claude")
        }
        if !usageStore.hasConfig {
            return String(localized: "settings.providers.claude.connecting")
        }
        var status = String(localized: "settings.providers.claude.connected")
        if usageStore.planType != .unknown {
            status += " · " + usageStore.planType.displayLabel
        }
        if let org = usageStore.organizationName, !org.isEmpty {
            status += " · " + org
        }
        return status
    }

    private func redetectClaude() {
        isRedetecting = true
        claudeMessage = nil
        // Asked of the store's own scope, so a main account pointed at a
        // custom config folder is checked against that folder (#294).
        guard usageStore.hasTokenSource() else {
            isRedetecting = false
            claudeMessage = String(localized: "connect.noclaudecode")
            claudeSucceeded = false
            return
        }
        Task {
            let result = await usageStore.connectAutoDetect()
            isRedetecting = false
            if result.success {
                claudeMessage = String(localized: "connect.oauth.success")
                claudeSucceeded = true
                usageStore.proxyConfig = settingsStore.proxyConfig
                usageStore.reloadConfig(thresholds: themeStore.thresholds)
                themeStore.syncToSharedFile()
            } else {
                claudeMessage = result.message
                claudeSucceeded = false
            }
        }
    }

    private func resetClaude() {
        isResettingClaude = true
        claudeMessage = nil
        Task {
            let result = await usageStore.resetConnection(thresholds: themeStore.thresholds)
            isResettingClaude = false
            claudeSucceeded = result.success
            claudeMessage = result.success
                ? String(localized: "settings.providers.reset.done")
                : result.message
            guard result.success else { return }
            usageStore.proxyConfig = settingsStore.proxyConfig
            usageStore.reloadConfig(thresholds: themeStore.thresholds)
            themeStore.syncToSharedFile()
        }
    }

    private func resetCodex() {
        isResettingCodex = true
        codexResult = nil
        Task {
            let result = await codexStore.resetConnection(thresholds: themeStore.thresholds)
            isResettingCodex = false
            codexResult = result.success
                ? ConnectionTestResult(
                    success: true,
                    message: String(localized: "settings.providers.reset.done")
                )
                : result
        }
    }

    private func testCodex() {
        isTestingCodex = true
        codexResult = nil
        Task {
            codexStore.handleAuthChange()
            codexResult = await codexStore.testConnection()
            isTestingCodex = false
        }
    }
}

// MARK: - Connection buttons

// File-level so every provider card, one per Claude account included,
// draws the same pair.

/// Unbind and rebind, for a connection a stale cache has broken. Quieter
/// than the check button on purpose: it is the answer when checking has
/// already failed, not the first thing to reach for. People were
/// reinstalling the app, and losing every setting with it, for want of
/// this button (#268).
@ViewBuilder
func providerResetButton(isRunning: Bool, action: @escaping () -> Void) -> some View {
    HStack(spacing: 6) {
        if isRunning {
            ProgressView().controlSize(.small).tint(DS.Palette.textSecondary)
        }
        Button(action: action) {
            Text("settings.providers.reset")
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(DS.Palette.textSecondary)
                .padding(.horizontal, DS.Spacing.sm)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isRunning)
        .opacity(isRunning ? 0.5 : 1)
        .help(String(localized: "settings.providers.reset.hint"))
    }
}

@ViewBuilder
func providerCheckButton(isRunning: Bool, action: @escaping () -> Void) -> some View {
    HStack(spacing: 6) {
        if isRunning {
            ProgressView().controlSize(.small).tint(DS.Palette.textSecondary)
        }
        Button(action: action) {
            Text("settings.providers.check")
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(DS.Palette.textPrimary.opacity(0.85))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(Color.white.opacity(0.08))
                        .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isRunning)
        .opacity(isRunning ? 0.5 : 1)
    }
}
