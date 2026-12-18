import SwiftUI

struct MainAppView: View {
    @EnvironmentObject private var usageStore: UsageStore
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var updateStore: UpdateStore
    @EnvironmentObject private var sessionStore: SessionStore
    @EnvironmentObject private var accountsStore: AccountsStore

    @State private var selectedSpace: AppSpace = .monitoring
    @State private var selectedSettingsSection: SettingsSection = .general
    @State private var selectedStudioSection: StudioSection = .popover
    @State private var showWhatsNew = false
    /// "Add your own source" from the release screen: the sheet over
    /// Settings > Providers, where the new source's card will appear.
    @State private var showsCustomSourceSheet = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Blur burst transition between spaces. `displayedSpace` lags
    // `selectedSpace` until the blur peak, where the content swap fires
    // inside `withTransaction(animation: nil)` so the swap is invisible
    // under the full blur (no implicit crossfade).
    @State private var displayedSpace: AppSpace = .monitoring
    @State private var transitionBlur: CGFloat = 0
    @State private var isTransitioningSpace = false

    // Hoisted from the child views so each store's cache outlives the
    // navigation-driven view destruction; re-entering a space hits warm
    // data instead of triggering a fresh load.
    @StateObject private var historyStore = HistoryStore()
    @StateObject private var insightsStore = MonitoringInsightsStore()

    var body: some View {
        Group {
            // Three states in the same window, not three windows: a fresh
            // install gets the wizard, an upgrade gets the release screen
            // once, everyone else gets the dashboard.
            if !settingsStore.hasCompletedOnboarding {
                onboardingContent
            } else if settingsStore.needsWhatsNew {
                WhatsNewView(onOpen: openFromWhatsNew)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(DS.Palette.bgElevated)
            } else {
                mainContent
            }
        }
        .environment(\.glowIntensity, settingsStore.glowIntensity)
        // On the Group, which outlives the switch from the release screen to
        // the dashboard, so the sheet can open as that switch happens.
        .sheet(isPresented: $showsCustomSourceSheet) {
            AddCustomSourceSheet(isPresented: $showsCustomSourceSheet)
        }
    }

    /// A release screen action: the screen is already marked seen, so land
    /// on Settings > Providers directly, with no blur between spaces (the
    /// dashboard was not on screen to blur from).
    private func openFromWhatsNew(_ destination: WhatsNewDestination) {
        selectedSettingsSection = .providers
        selectedSpace = .settings
        displayedSpace = .settings
        if destination == .addCustomSource {
            // Once the dashboard has replaced the release screen.
            DispatchQueue.main.async { showsCustomSourceSheet = true }
        }
    }

    // MARK: - Main

    private var mainContent: some View {
        VStack(spacing: DS.Spacing.sm) {
            // The window goes down to 600 points. The bar gives up the words it
            // can do without, the mode's first since its marks say the same
            // thing, rather than sliding its ends out of the window.
            ViewThatFits(in: .horizontal) {
                topBar(navLabels: true, switcher: .regular)
                topBar(navLabels: true, switcher: .dots)
                topBar(navLabels: false, switcher: .dots)
            }
            .padding(.top, DS.Spacing.xs)

            Group {
                switch displayedSpace {
                case .monitoring:
                    // Claude mode on an added account: the dashboard reads
                    // that account's store. Only the dashboard: Settings and
                    // Studio keep the main account's.
                    MonitoringView(insightsStore: dashboardInsights)
                        .environmentObject(dashboardStore)
                case .history:
                    HistoryView(store: historyStore)
                case .studio:
                    StudioRootView(selection: $selectedStudioSection)
                        // A selection takes the module's accent, system
                        // switches and sliders included (MASTER.md 7.1).
                        .tint(DS.Palette.accentStudio)
                case .settings:
                    SettingsRootView(selection: $selectedSettingsSection)
                        .tint(DS.Palette.accentSettings)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(displayedSpace)
            .blur(radius: reduceMotion ? 0 : transitionBlur)
            .opacity(reduceMotion ? max(0, 1 - transitionBlur) : 1)
            // Safety net: ensure no implicit animation runs on the
            // `displayedSpace` swap (the flip is also wrapped in
            // `withTransaction(animation: nil)` upstream).
            .animation(nil, value: displayedSpace)
        }
        .padding(.horizontal, DS.Spacing.sm)
        .padding(.bottom, DS.Spacing.sm)
        .dsWindowBackground()
        .overlayPreferenceValue(StudioPillAnchorKey.self) { anchor in
            if studioIntroVisible, let anchor {
                GeometryReader { geo in
                    let pill = geo[anchor]
                    let bubbleWidth: CGFloat = 260
                    let x = max(DS.Spacing.sm,
                                min(pill.midX - bubbleWidth / 2,
                                    geo.size.width - bubbleWidth - DS.Spacing.sm))
                    StudioIntroBubble(
                        arrowX: pill.midX - x,
                        onOpen: { showWhatsNew = true },
                        onDismiss: {
                            withAnimation(DS.Motion.springSnap) {
                                settingsStore.hasSeenStudioIntro = true
                            }
                        }
                    )
                    .frame(width: bubbleWidth)
                    .offset(x: x, y: pill.maxY + 4)
                    .transition(.opacity)
                }
            }
        }
        .overlay {
            if updateStore.updateState.isModalVisible {
                UpdateModalView()
                    .transition(.opacity)
                    .animation(DS.Motion.springSoft, value: updateStore.updateState.isModalVisible)
            }
        }
        .sheet(isPresented: $showWhatsNew, onDismiss: {
            // Every exit path is view-once: seeing the sheet is seeing the intro.
            settingsStore.hasSeenStudioIntro = true
        }) {
            WhatsNewSheet(
                onOpenStudio: {
                    settingsStore.hasSeenStudioIntro = true
                    showWhatsNew = false
                    selectedSpace = .studio
                },
                onLater: {
                    settingsStore.hasSeenStudioIntro = true
                    showWhatsNew = false
                }
            )
        }
        .onReceive(accountsStore.mainScopeChanged) { _ in
            // History and the insights read the main account's folder; a
            // move (#294) must not leave the previous folder's numbers up.
            insightsStore.invalidate()
            insightsStore.warmIfStale()
            historyStore.reload()
        }
        .onReceive(accountsStore.historyFoldersChanged) { account in
            // An extra History folder added or removed: the added accounts'
            // insights follow on their own, the main account's live here.
            if account.isMain {
                insightsStore.invalidate()
                insightsStore.warmIfStale()
            }
            historyStore.reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateToSection)) { notification in
            guard let payload = notification.userInfo?["section"] as? String,
                  let target = NavigationTarget.parse(payload) else { return }
            // No `withAnimation` wrap - the blur burst is driven by
            // `onChange(of: selectedSpace)` with its own contexts.
            selectedSpace = target.space
            if let sub = target.settingsSection {
                withAnimation(DS.Motion.springSnap) {
                    selectedSettingsSection = sub
                }
            }
            if let surface = target.studioSection {
                withAnimation(DS.Motion.springSnap) {
                    selectedStudioSection = surface
                }
            }
        }
        .onChange(of: selectedSpace) { _, newSpace in
            performSpaceTransition(to: newSpace)
            // Reaching the Studio by any road retires the discovery bubble.
            if newSpace == .studio && !settingsStore.hasSeenStudioIntro {
                settingsStore.hasSeenStudioIntro = true
            }
        }
    }

    private func topBar(navLabels: Bool, switcher: ProviderModeSwitcher.Size) -> some View {
        HStack(alignment: .center) {
            TopPillsNav(selection: $selectedSpace, showsLabels: navLabels)
                .padding(.leading, DS.Spacing.xs)

            Spacer(minLength: DS.Spacing.sm)

            // App-level chrome, deliberately not inside a page. The mode
            // scopes every surface at once, so putting it in the
            // Monitoring header made it compete with that page's own
            // filters and implied a page-level scope it does not have.
            // One control, in the window bar, driving everything.
            //
            // Shown only where something on screen answers to it. Studio
            // has its own scope control, and two controls that look alike
            // and do different jobs (one reads, one edits) is the
            // confusion rather than the fix. Settings has none: no page in
            // there is scoped by the mode, so the control sat above four
            // screens it changed nothing on, which reads as a broken
            // control rather than as a global one (#267).
            if displayedSpace == .monitoring || displayedSpace == .history {
                ProviderModeSwitcher(
                    size: switcher,
                    accent: displayedSpace == .monitoring ? DS.Palette.accentStats : DS.Palette.accentHistory
                )
                    .fixedSize()
                    .padding(.trailing, DS.Spacing.xs)
            }
        }
    }

    /// The Claude store the dashboard reads: the focused account's in Claude
    /// mode, the main one otherwise.
    private var dashboardStore: UsageStore {
        let focused = settingsStore.focusedClaudeAccount
        guard settingsStore.activeProviderMode == .claude, !focused.isMain,
              settingsStore.runningClaudeAccountIDs.contains(focused),
              let store = accountsStore.usageStore(for: focused) else { return usageStore }
        return store
    }

    /// The insights behind the dashboard's tiles, from the same account as
    /// `dashboardStore`: an added account's own folder in Claude mode on it,
    /// the main account's otherwise.
    private var dashboardInsights: MonitoringInsightsStore {
        let focused = settingsStore.focusedClaudeAccount
        guard settingsStore.activeProviderMode == .claude, !focused.isMain,
              settingsStore.runningClaudeAccountIDs.contains(focused),
              let insights = accountsStore.insightsStore(for: focused) else { return insightsStore }
        return insights
    }

    /// The one-shot Studio discovery bubble: upgrading users only (fresh
    /// installs get the flag set at onboarding completion), gone forever
    /// once seen, dismissed, or the Studio is visited.
    private var studioIntroVisible: Bool {
        settingsStore.hasCompletedOnboarding
            && !settingsStore.hasSeenStudioIntro
            && !showWhatsNew
    }

    // MARK: - Blur burst transition between spaces

    /// Drives the inter-space transition: easeIn ramp-up to peak blur,
    /// instant content swap (no implicit animation) while fully blurred,
    /// then easeOut ramp-down. Reduce-motion bypasses blur and fades the
    /// surface via opacity derived from the same `transitionBlur` ramp.
    private func performSpaceTransition(to newSpace: AppSpace) {
        guard newSpace != displayedSpace else { return }

        // A transition is already in flight. Don't start a second one - it
        // reconciles against the latest `selectedSpace` when it finishes
        // (see the swap and the tail re-check below), so rapid clicks never
        // leave the pill nav and the content showing different spaces.
        if isTransitioningSpace { return }
        isTransitioningSpace = true

        let rampUp: Double = reduceMotion ? 0.09 : 0.16
        let rampDown: Double = reduceMotion ? 0.09 : 0.24
        let blurPeak: CGFloat = 5

        withAnimation(.easeIn(duration: rampUp)) {
            transitionBlur = blurPeak
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + rampUp) {
            // Swap to the *current* selection, not the value captured when
            // this run started - the user may have clicked again during the
            // ramp-up, and the pill nav already reflects that newer choice.
            let target = self.selectedSpace
            withTransaction(Transaction(animation: nil)) {
                self.displayedSpace = target
            }

            withAnimation(.easeOut(duration: rampDown)) {
                self.transitionBlur = 0
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + rampDown) {
                self.isTransitioningSpace = false
                // If the selection moved on again after our swap, run once
                // more to catch up so content and selector stay in sync.
                if self.selectedSpace != self.displayedSpace {
                    self.performSpaceTransition(to: self.selectedSpace)
                }
            }
        }
    }

    // MARK: - Onboarding

    private var onboardingContent: some View {
        OnboardingView()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DS.Palette.bgElevated)
    }
}
