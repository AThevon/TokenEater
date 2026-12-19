import SwiftUI

/// One provider, one card, whatever it takes to set that provider up.
///
/// Claude used to need two cards: `ClaudeCodeCard` in the providers row for
/// detection, and `ConnectCard` in the behaviour row for the Keychain prompt.
/// Codex had one. So Claude took twice the space, and half of its setup sat
/// under a heading about how the app behaves, which is what made Claude read
/// as the app itself and OpenAI as an addendum. Authorizing a credential is
/// not a behaviour; it is that provider's setup, and it belongs on that
/// provider's card.
///
/// Every provider runs the same five states through the same slots. The
/// content differs where the platforms genuinely differ (Claude's third state
/// raises a system dialog, the others ask you to run a command), but the card,
/// the order and the place to look are the same. Claude and Codex keep their
/// own scenes and words; any other provider fills the same slots from its
/// descriptor (name, mark, login command) and what its source reported.
struct ProviderSetupCard: View {
    let provider: MetricProvider
    /// Its place in the row, which alternates the tilt.
    var index: Int = 0
    @ObservedObject var viewModel: OnboardingViewModel
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var accountsStore: AccountsStore
    @EnvironmentObject private var providersStore: ProvidersStore

    @State private var isMovingFolder = false
    @State private var folderFailure: AccountConnectResult?

    private let accent = DS.Palette.brandPrimary

    var body: some View {
        OnboardingCard(
            tilt: index.isMultiple(of: 2) ? .left : .right,
            title: provider.displayName,
            statusText: statusText,
            statusColor: statusColor,
            accent: accent,
            mark: {
                ProviderGlyph(provider: provider, size: 13)
                    .foregroundStyle(isTracked && state == .ready
                                     ? accent : DS.Palette.textSecondary)
            },
            badge: { OnboardingSourceLabel(text: sourceLabel) },
            scene: {
                scene
                    // Tracking off is a state of the whole card, not a line of
                    // text under it: the scene desaturates so a glance at the
                    // row says which providers are on.
                    .opacity(isTracked ? 1 : 0.42)
                    .saturation(isTracked ? 1 : 0.5)
            },
            control: { control }
        )
        .onAppear { refresh() }
        // The view model owns its own store (environment objects are not
        // reachable from a `@StateObject` initializer), so the switches have
        // to be mirrored back or progress would not move when one is flicked.
        .onChange(of: settingsStore.claudeEnabled) { _, _ in viewModel.syncTracking(from: settingsStore) }
        .onChange(of: settingsStore.codexEnabled) { _, _ in viewModel.syncTracking(from: settingsStore) }
        .onChange(of: settingsStore.otherProvidersEnabled) { _, _ in viewModel.syncTracking(from: settingsStore) }
    }

    // MARK: - State

    private var state: ProviderSetupState { viewModel.setupState(for: provider) }

    private var isTracked: Bool { settingsStore.isProviderEnabled(provider) }

    /// The last provider standing cannot be turned off. The store allows it so
    /// its own state stays simple; refusing it here is cheaper than an app
    /// with nothing left to show and an error explaining why.
    private var isLastTracked: Bool {
        isTracked && settingsStore.activeProviders.count < 2
    }

    private var descriptor: ProviderDescriptor? { ProviderRegistry.descriptor(for: provider) }

    /// What the app reads for a provider that is not Claude or Codex, in the
    /// shared words.
    private var summary: ProviderConnectionSummary? {
        guard let descriptor, let auth = viewModel.providerStatuses[provider] else { return nil }
        return ProviderConnectionSummary(descriptor: descriptor, auth: auth)
    }

    private var loginCommand: String {
        providersStore.store(for: provider)?.loginCommand ?? descriptor?.setup.loginCommand ?? ""
    }

    private var sourceLabel: String {
        switch provider {
        case .claude: return String(localized: "onboarding.provider.claude.source")
        case .codex:  return String(localized: "onboarding.provider.codex.source")
        default:      return String(localized: "onboarding.provider.generic.source")
        }
    }

    // MARK: - Scene

    /// Claude's scene, plus the way out for someone whose Claude Code runs
    /// with `CLAUDE_CONFIG_DIR` (#294): until the main account points at
    /// that folder, nothing is found in `~/.claude`.
    @ViewBuilder
    private var scene: some View {
        if provider == .claude, showsConfigDirLink {
            VStack(spacing: 0) {
                sceneBody
                configDirLink
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }
        } else {
            sceneBody
        }
    }

    private var showsConfigDirLink: Bool {
        switch state {
        case .notInstalled, .needsAction, .failed: return true
        case .checking, .ready: return false
        }
    }

    private var configDirLink: some View {
        let custom = accountsStore.mainRecord.configDir
        let label = custom.map {
            String(
                format: String(localized: "onboarding.claude.configDir.current"),
                ClaudeConfigDirResolver.displayPath($0, home: ClaudeConfigDirResolver.realHome())
            )
        } ?? String(localized: "onboarding.claude.configDir")
        return VStack(spacing: 4) {
            Button(action: chooseConfigDir) {
                HStack(spacing: 4) {
                    if isMovingFolder {
                        ProgressView().controlSize(.mini).tint(.white)
                    } else {
                        Image(systemName: "folder")
                    }
                    Text(label)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isMovingFolder)

            if let folderFailure {
                Text(folderFailure.userMessage)
                    .font(.system(size: 9.5))
                    .foregroundStyle(DS.Palette.semanticWarning)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func chooseConfigDir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: ClaudeConfigDirResolver.realHome(), isDirectory: true)
        panel.prompt = String(localized: "accounts.add.choose.prompt")
        panel.message = String(localized: "accounts.mainFolder.choose.message")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isMovingFolder = true
        folderFailure = nil
        let proxy = settingsStore.proxyConfig
        Task {
            let result = await accountsStore.setMainConfigDir(url.path, proxyConfig: proxy)
            isMovingFolder = false
            NSApp.activate(ignoringOtherApps: true)
            switch result {
            case .moved:
                viewModel.connectionStatus = .idle
                refresh()
            case .refused(let reason):
                folderFailure = reason
            }
        }
    }

    @ViewBuilder
    private var sceneBody: some View {
        switch state {
        case .checking:
            VStack(spacing: 8) {
                ProgressView().tint(.white)
                Text("onboarding.provider.checking")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.55))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .notInstalled:
            installGuide
                .padding(10)

        case .needsAction:
            switch provider {
            case .claude: keyScene
            case .codex:  commandScene(command: ProviderRegistry.codex.setup.loginCommand,
                                       caption: String(localized: "onboarding.provider.codex.signin.scene"))
            default:      commandScene(command: loginCommand,
                                       caption: summary?.state == .untrackable
                                           ? String(localized: "onboarding.provider.generic.untrackable.scene")
                                           : String(localized: "onboarding.provider.generic.signin.scene"))
            }

        case .ready:
            switch provider {
            case .claude: terminalPreview.padding(10)
            case .codex:
                loginScene(title: String(localized: "codex.status.connected"), detail: accountLine)
                    .padding(10)
            default:
                loginScene(title: summary?.lead ?? "", detail: summary?.facts.joined(separator: " · ") ?? "")
                    .padding(10)
            }

        case .failed(let message):
            failureScene(message)
        }
    }

    /// Claude's third state. No fake macOS dialog: an icon and one line of
    /// brief, so the real system prompt is not a surprise.
    private var keyScene: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.12))
                    .frame(width: 52, height: 52)
                Image(systemName: "key.fill")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(accent)
                    .rotationEffect(.degrees(-15))
            }
            .shadow(color: accent.opacity(0.4), radius: 14)

            Text("onboarding.card.connect.idle.scene")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .padding(.horizontal, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// OpenAI's third state. The work happens in a terminal, so the card shows
    /// the exact command rather than a button that cannot do it for you.
    private func commandScene(command: String, caption: String) -> some View {
        VStack(spacing: 10) {
            Text(command)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(red: 0.02, green: 0.03, blue: 0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color.white.opacity(0.07), lineWidth: 1)
                )
                .textSelection(.enabled)

            Text(caption)
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .padding(.horizontal, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var terminalPreview: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 7, height: 7)
                Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 7, height: 7)
                Circle().fill(Color(red: 0.15, green: 0.79, blue: 0.25)).frame(width: 7, height: 7)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.025))
            .overlay(
                Rectangle().fill(Color.white.opacity(0.04)).frame(height: 1),
                alignment: .bottom
            )

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text("~/proj").foregroundStyle(accent)
                    Text("$").foregroundStyle(.white.opacity(0.4))
                    Text("claude --version").foregroundStyle(.white)
                }
                Text("claude code 2.0.4").foregroundStyle(.white.opacity(0.55))
                Text("\u{2713} authorized").foregroundStyle(accent)
                HStack(spacing: 4) {
                    Text("~/proj").foregroundStyle(accent)
                    Text("$").foregroundStyle(.white.opacity(0.4))
                    BlinkingCursor(color: accent)
                }
            }
            .font(.system(size: 9, design: .monospaced))
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(red: 0.02, green: 0.03, blue: 0.04))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Color.white.opacity(0.05), lineWidth: 1)
        )
    }

    /// A signed-in login: the provider's mark, then the plan and the token's
    /// validity.
    private func loginScene(title: String, detail: String) -> some View {
        HStack(spacing: 11) {
            ProviderGlyph(provider: provider, size: 22)
                .foregroundStyle(accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Text(detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.white.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .foregroundStyle(Color.white.opacity(0.12))
        )
    }

    private var accountLine: String {
        var parts: [String] = []
        let plan = viewModel.codexStatus.planType
        if plan != .unknown { parts.append(plan.displayLabel) }
        if case .chatgpt(_, _, let expiresAt) = viewModel.codexStatus, let expiresAt {
            parts.append(String(
                format: String(localized: "codex.status.validUntil"),
                expiresAt.formatted(date: .abbreviated, time: .omitted)
            ))
        }
        return parts.joined(separator: " · ")
    }

    private func failureScene(_ message: String) -> some View {
        VStack(spacing: 7) {
            ZStack {
                Circle()
                    .fill(DS.Palette.semanticError.opacity(0.16))
                    .frame(width: 38, height: 38)
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(DS.Palette.semanticError)
            }
            Text(message)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
                .lineLimit(3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var installGuide: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(installSteps.enumerated()), id: \.offset) { index, key in
                HStack(alignment: .top, spacing: 7) {
                    Text("\(index + 1)")
                        .font(.system(size: 8, weight: .heavy))
                        .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.29))
                        .frame(width: 14, height: 14)
                        .background(Circle().fill(Color(red: 1.0, green: 0.62, blue: 0.04).opacity(0.18)))
                    Text(key)
                        .font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var installSteps: [String] {
        switch provider {
        case .claude:
            return [String(localized: "onboarding.card.claudecode.notfound.step1"),
                    String(localized: "onboarding.card.claudecode.notfound.step2"),
                    String(localized: "onboarding.card.claudecode.notfound.step3")]
        case .codex:
            return [String(localized: "onboarding.provider.codex.notfound.step1"),
                    String(localized: "onboarding.provider.codex.notfound.step2"),
                    String(localized: "onboarding.provider.codex.notfound.step3")]
        // The same three steps, in the provider's own name and command.
        default:
            return [String(format: String(localized: "onboarding.provider.generic.notfound.step1"), provider.displayName),
                    String(format: String(localized: "onboarding.provider.generic.notfound.step2"), loginCommand),
                    String(localized: "onboarding.provider.generic.notfound.step3")]
        }
    }

    // MARK: - Control

    /// The action, then the switch. The switch is present in every state on
    /// purpose: "I do not use this one" is an answer to the question this row
    /// asks, and a provider that is enabled but broken would otherwise be a
    /// step the user can neither complete nor drop.
    private var control: some View {
        HStack(spacing: 8) {
            actionButton
            ProviderTrackingSwitch(provider: provider, isOn: isTracked) { tracking in
                Toggle("", isOn: tracking)
                    .toggleStyle(SwitchToggleStyle(tint: DS.Palette.brandPrimary))
                    .controlSize(.mini)
                    .labelsHidden()
                    .accessibilityLabel(Text(verbatim: provider.displayName))
                    .disabled(isLastTracked)
                    .opacity(isLastTracked ? 0.45 : 1)
                    .help(isLastTracked ? String(localized: "onboarding.provider.lastOne") : "")
            }
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch state {
        case .checking, .ready:
            EmptyView()

        case .notInstalled:
            OnboardingActionButton(label: String(localized: "settings.redetect")) { refresh() }

        case .needsAction:
            switch provider {
            // The only state where the app can do the work itself: the button
            // raises the real Keychain prompt. OpenAI's equivalent happens in
            // a terminal, so its card shows the command and re-reads after.
            case .claude:
                OnboardingActionButton(
                    label: String(localized: "onboarding.card.connect.authorize"),
                    isProminent: true
                ) { viewModel.connect() }
            // Codex and the others: the sign-in happens in a terminal, so
            // the card shows the command and re-reads after.
            default:
                OnboardingActionButton(label: String(localized: "settings.redetect")) { refresh() }
            }

        case .failed:
            OnboardingActionButton(label: String(localized: "settings.redetect")) {
                if provider == .claude { viewModel.connectionStatus = .idle }
                refresh()
            }
        }
    }

    // MARK: - Status line

    private var statusText: String {
        if state == .ready, !isTracked { return String(localized: "onboarding.provider.trackingOff") }
        switch state {
        case .checking:
            return String(localized: "onboarding.card.claudecode.status.checking")
        case .notInstalled:
            switch provider {
            case .claude: return String(localized: "onboarding.card.claudecode.status.notfound")
            case .codex:  return String(localized: "codex.status.notInstalled")
            default:      return summary?.lead ?? ""
            }
        case .needsAction:
            switch provider {
            case .claude:
                return String(localized: "onboarding.card.connect.status.idle")
            case .codex:
                return viewModel.codexStatus == .apiKeyOnly
                    ? String(localized: "codex.status.apiKey")
                    : String(localized: "codex.status.noCredentials")
            default:
                return summary?.lead ?? ""
            }
        case .ready:
            switch provider {
            case .claude: return String(localized: "onboarding.provider.claude.status.ready")
            case .codex:  return String(localized: "codex.status.connected")
            default:      return summary?.lead ?? ""
            }
        case .failed:
            switch provider {
            case .claude: return String(localized: "onboarding.card.connect.status.failed")
            case .codex:  return String(localized: "codex.status.expired")
            default:      return String(localized: "provider.status.expired")
            }
        }
    }

    private var statusColor: Color {
        if state == .ready, !isTracked { return .white.opacity(0.3) }
        switch state {
        case .checking:     return .white.opacity(0.3)
        case .notInstalled: return Color(red: 1.0, green: 0.62, blue: 0.04)
        case .needsAction:  return Color(red: 1.0, green: 0.62, blue: 0.04)
        case .ready:        return accent
        case .failed:       return DS.Palette.semanticError
        }
    }

    // MARK: - Actions

    private func refresh() {
        viewModel.useProviders(providersStore)
        viewModel.checkProvider(provider)
        viewModel.syncTracking(from: settingsStore)
    }
}

/// Terminal cursor that blinks via on/off opacity. Pulled out so the terminal
/// preview stays declarative.
private struct BlinkingCursor: View {
    let color: Color
    @State private var visible = true

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(width: 4, height: 9)
            .opacity(visible ? 1 : 0)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.5).repeatForever(autoreverses: true)) {
                    visible = false
                }
            }
    }
}
