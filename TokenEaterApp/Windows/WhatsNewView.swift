import SwiftUI

/// Shown once when a release line with a screen of its own lands
/// (`SettingsStore.whatsNewLine`), in the dashboard window, in the slot the
/// wizard uses on a fresh install. Settings > General replays it.
///
/// Like the screens before it, it teaches with the app's own pieces rather
/// than pictures of them: a sample menu bar drawn by the real
/// `MenuBarRenderer` with each provider's mark, the dashboard's real rows of
/// All, and the custom source sheet's real preview card. The numbers are
/// made up (`WhatsNewSample`); nothing on this screen reads a login or
/// writes a setting by itself. Each pane ends in its action, done right
/// here: the Copilot and Gemini cards of Settings with their switches, and
/// the custom source and History folders sheets over the screen, so trying
/// a new thing never loses the user's place. Only Done and Skip close it.
struct WhatsNewView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var providersStore: ProvidersStore
    @EnvironmentObject private var accountsStore: AccountsStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var pane: WhatsNewPane = .providers
    /// The custom source pane's steps, ticked one after the other the way
    /// the sheet's checklist ticks as the file lands. All three at once when
    /// motion is reduced.
    @State private var stepsDone = 0
    /// One clock for every sample on screen, so the countdowns agree.
    @State private var now = Date()
    /// Heights of the scroll area and of the pane in it, for the fade that
    /// says there is more below.
    @State private var viewportHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var showsCustomSource = false
    @State private var showsHistoryFolders = false
    private let fadeHeight: CGFloat = 28

    private var panes: [WhatsNewPane] { WhatsNewPane.allCases }
    private var isLast: Bool { pane == panes.last }
    private var overflows: Bool { contentHeight > viewportHeight + 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            brandBar

            // The frame is remembered, down to 600x440, which cuts every
            // pane. Scrolls only when it has to, and then says so: a visible
            // scroller and the last lines fading out.
            ScrollView(.vertical) {
                Group {
                    switch pane {
                    case .providers: providersPane
                    case .customSource: customSourcePane
                    case .history: historyPane
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: WhatsNewContentHeightKey.self, value: proxy.size.height)
                    }
                )
                // Room to scroll the last line clear of the fade.
                .padding(.bottom, overflows ? fadeHeight : 0)
            }
            .scrollIndicators(.visible)
            .scrollBounceBehavior(.basedOnSize)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: WhatsNewViewportHeightKey.self, value: proxy.size.height)
                }
            )
            .onPreferenceChange(WhatsNewContentHeightKey.self) { contentHeight = $0 }
            .onPreferenceChange(WhatsNewViewportHeightKey.self) { viewportHeight = $0 }
            .mask {
                VStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(
                        colors: [.black, .black.opacity(overflows ? 0 : 1)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: fadeHeight)
                }
            }
            .padding(.top, DS.Spacing.md)

            // A fixed gap under the header with the footer pinned, rather than
            // centring: the panes are different heights, and centring made
            // the title jump vertically on every Next.
            Spacer(minLength: DS.Spacing.sm)

            footer
        }
        .padding(.horizontal, 28)
        .padding(.top, 22)
        .padding(.bottom, 18)
        // One measure for everything: the subtitle stays near 65 characters
        // and the rows stop stretching their two ends apart.
        .frame(maxWidth: 620, maxHeight: .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Chrome

    private var brandBar: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSImage(named: "AppIcon") ?? NSApp.applicationIconImage)
                .resizable()
                .frame(width: 22, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text("TokenEater \(SettingsStore.currentVersion)")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(DS.Palette.textSecondary)
            Spacer()
            Button(action: finish) {
                Text("whatsNew.skip")
                    .font(.system(size: 11))
                    .foregroundStyle(DS.Palette.textTertiary)
            }
            .buttonStyle(.plain)
        }
    }

    private var footer: some View {
        HStack(spacing: DS.Spacing.sm) {
            HStack(spacing: 6) {
                ForEach(panes) { index in
                    Capsule()
                        .fill(index == pane ? DS.Palette.textPrimary.opacity(0.8) : Color.white.opacity(0.16))
                        .frame(width: index == pane ? 16 : 6, height: 6)
                        .animation(reduceMotion ? nil : DS.Motion.springSnap, value: pane)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(format: String(localized: "whatsNew.pageOf"), pane.rawValue + 1, panes.count))
            Spacer()
            if pane != panes.first {
                secondaryButton("whatsNew.back") { move(by: -1) }
            }
            primaryButton(isLast ? "whatsNew.done" : "whatsNew.next") {
                if isLast { finish() } else { move(by: 1) }
            }
        }
    }

    // MARK: - Panes

    /// Copilot and Gemini next to Claude and Codex: the menu bar with each
    /// provider's mark, then the rows All folds the new two into, drawn by
    /// the dashboard's own row.
    private var providersPane: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            title("whatsNew.providers.title", "whatsNew.providers.body")

            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                menuBarSample
                VStack(spacing: DS.Spacing.xs) {
                    ForEach(WhatsNewSample.rows(now: now)) { row in
                        DashboardSectionRow(summary: row.summary, expanded: false) {
                            DashboardColumnHeader(title: ProviderMode.provider(row.provider).localizedLabel) {
                                ProviderGlyph(provider: row.provider, size: 11)
                                    .foregroundStyle(DS.Palette.textTertiary)
                            }
                        } onToggle: {}
                    }
                }
                .allowsHitTesting(false)
            }
            .padding(DS.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(panel)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "whatsNew.providers.sampleLabel"))

            // The switches right under the sample, where the default size
            // still shows them; what each surface does reads below.
            newProviderCards

            VStack(alignment: .leading, spacing: 7) {
                featureRow("menubar.rectangle", "whatsNew.providers.menuBar.title", "whatsNew.providers.menuBar.text")
                featureRow("rectangle.grid.1x2", "whatsNew.providers.dashboard.title", "whatsNew.providers.dashboard.text")
                featureRow("slider.horizontal.3", "whatsNew.providers.studio.title", "whatsNew.providers.studio.text")
                featureRow("bell", "whatsNew.providers.alerts.title", "whatsNew.providers.alerts.text")
            }
        }
    }

    /// Copilot's and Gemini's own Settings cards, switch and all: turned on
    /// here, a provider is on everywhere, and the card says at once whether
    /// its login was found or what to run.
    private var newProviderCards: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Text("whatsNew.providers.hint")
                .font(.system(size: 11))
                .foregroundStyle(DS.Palette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Self.newProviders) { id in
                if let store = providersStore.store(for: id) {
                    if id == .gemini {
                        ProviderStoreCard(store: store, lockedReason: lockedReason(for: id), showsSupport: false) {
                            GeminiProviderSection(store: store)
                        }
                    } else {
                        ProviderStoreCard(store: store, lockedReason: lockedReason(for: id), showsSupport: false)
                    }
                }
            }
        }
        // The cards read what their store last saw; ask again, off the main
        // actor, so a login made since launch shows up.
        .task {
            for id in Self.newProviders {
                await providersStore.store(for: id)?.detectAuthStateInBackground()
            }
        }
    }

    private static let newProviders: [ProviderID] = [.copilot, .gemini]

    /// The last provider on cannot be turned off, as in Settings.
    private func lockedReason(for id: ProviderID) -> String {
        settingsStore.activeProviders == [id] ? String(localized: "settings.providers.lastOne") : ""
    }

    /// Any other tool, in the sheet's three steps, ending on the preview
    /// card the sheet shows once the file is right.
    private var customSourcePane: some View {
        let document = WhatsNewSample.customSourceDocument(now: now)
        let name = WhatsNewSample.customSourceName
        return VStack(alignment: .leading, spacing: DS.Spacing.md) {
            title("whatsNew.custom.title", "whatsNew.custom.body")

            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                HStack(alignment: .top, spacing: DS.Spacing.sm) {
                    step(1, "whatsNew.custom.step1.title", "whatsNew.custom.step1.text")
                    step(2, "whatsNew.custom.step2.title", "whatsNew.custom.step2.text")
                    step(3, "whatsNew.custom.step3.title", "whatsNew.custom.step3.text")
                }
                // Laid out from the start and only faded in, so nothing
                // below it moves when it arrives.
                CustomSourcePreview(
                    name: name,
                    glyph: .initial(ProviderDescriptor.initial(of: name)),
                    document: document,
                    now: now
                )
                .allowsHitTesting(false)
                .opacity(stepsDone >= 3 ? 1 : 0)
                .accessibilityHidden(stepsDone < 3)
            }
            .padding(DS.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(panel)

            Text("whatsNew.custom.privacy")
                .font(.system(size: 11))
                .foregroundStyle(DS.Palette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            action("whatsNew.custom.action", symbol: "plus.circle", hint: "whatsNew.custom.hint") {
                showsCustomSource = true
            }
        }
        .task { await playSteps() }
        .sheet(isPresented: $showsCustomSource) {
            AddCustomSourceSheet(isPresented: $showsCustomSource)
        }
    }

    /// History folders, then the smaller changes in one short list.
    private var historyPane: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            title("whatsNew.history.title", "whatsNew.history.body")

            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                highlightRow("desktopcomputer", "whatsNew.history.folders.title", "whatsNew.history.folders.text")
                highlightRow("square.on.square", "whatsNew.history.once.title", "whatsNew.history.once.text")
            }
            .padding(DS.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(panel)

            action("whatsNew.history.action", symbol: "folder.badge.plus", hint: "whatsNew.history.hint") {
                showsHistoryFolders = true
            }
            .sheet(isPresented: $showsHistoryFolders) {
                HistoryFoldersSheet(
                    accountID: .main,
                    isPresented: $showsHistoryFolders,
                    choosesAccount: accountsStore.records.count > 1
                )
            }

            VStack(alignment: .leading, spacing: 7) {
                Text("whatsNew.more.title")
                    .textCase(.uppercase)
                    .font(DS.Typography.micro)
                    .tracking(1.2)
                    .foregroundStyle(DS.Palette.textTertiary)
                    .padding(.bottom, 2)
                bullet("whatsNew.more.watchers")
                bullet("whatsNew.more.cadences")
                bullet("whatsNew.more.wording")
            }
            .padding(.top, DS.Spacing.xs)
        }
    }

    // MARK: - Samples

    /// The four providers' bar, drawn by the renderer the status item uses,
    /// with the user's own theme and Smart Color settings.
    private var menuBarSample: some View {
        // Drawn dark like the real bar over its dark backdrop, or the period
        // labels and the marks would vanish.
        let image = MenuBarRenderer.drawnDark(MenuBarRenderer.renderWithHitRects(
            WhatsNewSample.menuBar(look: .init(theme: themeStore, settings: settingsStore), now: now)
        ).image)
        let scale: CGFloat = 1.5
        return HStack {
            Spacer(minLength: 0)
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: image.size.width * scale, height: image.size.height * scale)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(hex: "#1E1E1E"))
        )
    }

    /// One step of the sheet: its number, ticked once it is done.
    private func step(_ index: Int, _ heading: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        let done = stepsDone >= index
        return VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Circle()
                    .fill(done ? DS.Palette.semanticSuccess.opacity(0.16) : Color.white.opacity(0.06))
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(DS.Palette.semanticSuccess)
                        .transition(.opacity)
                } else {
                    Text(verbatim: "\(index)")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(DS.Palette.textSecondary)
                }
            }
            .frame(width: 22, height: 22)
            Text(heading)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DS.Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(DS.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }

    /// Ticks the three steps in turn, then shows the preview. Replayed on
    /// every visit to the pane; still when motion is reduced.
    private func playSteps() async {
        guard !reduceMotion else {
            stepsDone = 3
            return
        }
        for index in 1...3 {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(DS.Motion.easeOut) { stepsDone = index }
        }
    }

    // MARK: - Pieces

    private var panel: some View {
        RoundedRectangle(cornerRadius: DS.Radius.card)
            .fill(DS.Palette.bgElevated.opacity(0.55))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card)
                    .stroke(DS.Palette.glassBorderLo, lineWidth: 1)
            )
    }

    private func title(_ heading: LocalizedStringKey, _ body: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(heading)
                .font(DS.Typography.title1)
                .foregroundStyle(DS.Palette.textPrimary)
            Text(body)
                .font(.system(size: 13))
                .foregroundStyle(DS.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// One line per surface: what it now does with every provider.
    private func featureRow(_ icon: String, _ heading: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.xs) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(DS.Palette.textTertiary)
                .frame(width: 18)
            (Text(heading).fontWeight(.semibold).foregroundColor(DS.Palette.textPrimary)
                + Text(verbatim: "  ")
                + Text(text).foregroundColor(DS.Palette.textSecondary))
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func highlightRow(_ icon: String, _ heading: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: DS.Spacing.sm) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(DS.Palette.textSecondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
            VStack(alignment: .leading, spacing: 3) {
                Text(heading)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DS.Palette.textPrimary)
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(DS.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func bullet(_ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.xs) {
            Circle()
                .fill(DS.Palette.textTertiary)
                .frame(width: 4, height: 4)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(DS.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A pane's action, which opens its sheet over the screen, with a line
    /// on where to find it later.
    private func action(
        _ key: LocalizedStringKey,
        symbol: String,
        hint: LocalizedStringKey,
        perform: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: DS.Spacing.sm) {
            WhatsNewActionButton(title: key, symbol: symbol, action: perform)
            Text(hint)
                .font(.system(size: 11))
                .foregroundStyle(DS.Palette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func primaryButton(_ key: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(key)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DS.Palette.bgElevated)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(Capsule().fill(DS.Palette.textPrimary.opacity(0.92)))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
    }

    private func secondaryButton(_ key: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(key)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DS.Palette.textSecondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.white.opacity(0.06)))
        }
        .buttonStyle(.plain)
    }

    private func move(by offset: Int) {
        guard let next = WhatsNewPane(rawValue: pane.rawValue + offset) else { return }
        // The steps start unticked before the pane shows, so a second
        // visit does not flash the last one's ticks.
        stepsDone = reduceMotion ? 3 : 0
        pane = next
        now = Date()
    }

    private func finish() {
        settingsStore.markWhatsNewSeen()
    }
}

// MARK: - Action button

/// The pane's action: the Settings accent, since every one of them lands in
/// Settings, with a hover like every clickable element in the window.
private struct WhatsNewActionButton: View {
    let title: LocalizedStringKey
    let symbol: String
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(DS.Palette.textPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                Capsule()
                    .fill(DS.Palette.accentSettings.opacity(hovering ? 0.26 : 0.18))
                    .overlay(Capsule().stroke(DS.Palette.accentSettings.opacity(hovering ? 0.6 : 0.42), lineWidth: 1))
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { inside in
            withAnimation(reduceMotion ? nil : DS.Motion.springSnap) { hovering = inside }
        }
    }
}

// MARK: - Scroll measures

private struct WhatsNewContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct WhatsNewViewportHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
