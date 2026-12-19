import SwiftUI

// MARK: - Session Trait View

struct SessionTraitView: View {
    let session: ClaudeSession
    let proximity: CGFloat // 0 = collapsed capsule, 1 = fully expanded card
    var scale: CGFloat = 1.0
    var leftSide: Bool = false
    /// When non-nil, overrides `settingsStore.watcherStyle` for this
    /// instance only. Used by Settings > Watchers preview cards which
    /// must show both Frost and Neon side by side regardless of which
    /// style the user has selected. Live overlay rendering and onboarding
    /// previews leave this nil so they follow the user's choice.
    var forcedStyle: WatcherStyle? = nil
    /// The colour of the Claude account the session runs under, drawn as a
    /// dot before its title. Nil (one running account, previews) draws
    /// nothing, so the card is the one it always was.
    var accountColorHex: String? = nil
    var onTap: (() -> Void)?

    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var isPressed = false
    @State private var nudging = false

    // MARK: - Display logic (simple vs detailed)

    private var isDetailed: Bool { settingsStore.watchersDetailedMode }
    private var style: WatcherStyle { forcedStyle ?? settingsStore.watcherStyle }
    private var displayMode: WatcherDisplayMode { settingsStore.watcherDisplayMode }

    private var needsAttention: Bool {
        session.state == .idle || session.state == .waiting
    }

    private var isActive: Bool {
        if isDetailed {
            switch session.state {
            case .thinking, .toolExec, .waiting, .subagent: return true
            case .idle, .compacting: return false
            }
        } else {
            switch session.state {
            case .idle, .waiting: return false
            case .thinking, .toolExec, .subagent, .compacting: return true
            }
        }
    }

    private var status: WatcherStatus { WatcherStatus(session.state, detailed: isDetailed) }

    private var stateColor: Color { status.frostColor }

    /// Neon: more saturated version of stateColor
    private var neonColor: Color { status.neonColor }

    /// Active color depends on style
    private var activeColor: Color {
        switch style {
        case .neon: return neonColor
        case .frost: return stateColor
        }
    }

    private var stateLabel: String { status.cardLabel }

    // MARK: - Style-dependent properties

    private var fontDesign: Font.Design {
        style == .neon ? .monospaced : .rounded
    }

    // MARK: - Interpolated dimensions

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * max(0, min(1, t))
    }

    private var itemWidth: CGFloat { lerp(5 * scale, 185 * scale, proximity) }
    private var itemHeight: CGFloat { lerp(22 * scale, 46 * scale, proximity) }
    private var cornerRadius: CGFloat { lerp(2.5, 10, proximity) }
    private var textOpacity: Double { min(1, max(0, Double(proximity - 0.35) / 0.3)) }
    private var materialOpacity: Double { min(1, max(0, Double(proximity - 0.15) / 0.5)) }
    private var barWidth: CGFloat { lerp(5 * scale, 3 * scale, proximity) }

    /// Trailing (or leading, in left-dock mode) padding used to keep the
    /// source icon from visually overlapping truncated branch names. Only
    /// applied where a detail follows the state on the row the icon occupies;
    /// branchPriority mode puts the branch on the title row above the icon
    /// and doesn't need it.
    private var reservedIconPadding: CGFloat {
        session.sourceKind != .unknown && proximity > 0.5 ? 14 * scale : 0
    }

    /// Nudge: the bar a session is at rest keeps springing out from the dock
    /// until the user looks at it. Every shape that makes up the bar moves
    /// alike.
    private var nudge: PulsingShape.Stretch? {
        guard nudging else { return nil }
        return .init(scale: 1.8, pivot: leftSide ? .leading : .trailing, spring: Spring(response: 0.5, dampingRatio: 0.4))
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: proximity > 0.15 ? 8 : 0) {
            if leftSide {
                textContent
                accentIndicator
            } else {
                accentIndicator
                textContent
            }
        }
        .padding(.horizontal, lerp(0, 10 * scale, proximity))
        .padding(.vertical, lerp(2 * scale, 8 * scale, proximity))
        .frame(
            width: itemWidth,
            height: itemHeight,
            alignment: leftSide ? .trailing : .leading
        )
        .background { backgroundForStyle }
        .overlay(alignment: .bottom) { neonContextProgressBar }
        .overlay(alignment: leftSide ? .bottomLeading : .bottomTrailing) { sourceIcon }
        .scaleEffect(isPressed ? 0.96 : 1.0)
        .onTapGesture {
            guard proximity > 0.3 else { return }
            withAnimation(.spring(response: 0.15, dampingFraction: 0.6)) {
                isPressed = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                    isPressed = false
                }
                onTap?()
            }
        }
        .onChange(of: session.state) { oldState, newState in
            let wasAttention = (oldState == .idle || oldState == .waiting)
            let isAttention = (newState == .idle || newState == .waiting)
            if !wasAttention && isAttention && proximity <= 0.15 {
                startNudge()
            } else if !isAttention {
                stopNudge()
            }
        }
        .onChange(of: proximity > 0.15) { _, isNear in
            if isNear && nudging {
                stopNudge()
            }
        }
        .onChange(of: settingsStore.watcherAnimationsEnabled) { _, enabled in
            if !enabled { stopNudge() }
        }
    }

    // MARK: - Background per style

    @ViewBuilder
    private var backgroundForStyle: some View {
        switch style {
        case .frost:
            frostBackground
        case .neon:
            neonBackground
        }
    }

    @ViewBuilder
    private var frostBackground: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(.black.opacity(0.55))
                .shadow(color: .black.opacity(Double(proximity) * 0.1 / 0.55), radius: 6, y: 2)
                .opacity(materialOpacity)

            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(.ultraThinMaterial)
                .opacity(materialOpacity)

            restingShape(color: stateColor, glow: .init(opacity: 0.2...0.7, radius: 3...8), opacity: 0.85)

            if proximity > 0.3 {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(stateColor.opacity(0.15), lineWidth: 0.5)
                    .opacity(materialOpacity)
            }
        }
    }

    @ViewBuilder
    private var neonBackground: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(.black.opacity(0.85))
                .shadow(color: neonColor.opacity(Double(proximity) * 0.25 / 0.85), radius: 8)
                .opacity(materialOpacity)

            restingShape(color: neonColor, glow: .init(opacity: 0.3...0.9, radius: 5...12), opacity: 0.9)

            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(neonColor.opacity(0.8), lineWidth: 1.5)
                .opacity(materialOpacity)
        }
    }

    /// The small bar a session is until the dock opens, glowing while it
    /// works. The glow is cast by this shape alone: a shadow on the whole
    /// card is drawn once more behind each text and icon inside it.
    private func restingShape(color: Color, glow: PulsingShape.Glow, opacity: Double) -> some View {
        let glows = isActive && proximity < 0.3
        // The glow is dimmed with the shape under it: ask for as much more.
        let lit = PulsingShape.Glow(
            opacity: (glow.opacity.lowerBound / opacity)...min(1, glow.opacity.upperBound / opacity),
            radius: glow.radius
        )
        return PulsingShape(
            color: color,
            cornerRadius: cornerRadius,
            glow: glows ? lit : nil,
            duration: 1.2,
            isPulsing: glows && settingsStore.watcherAnimationsEnabled,
            stretch: nudge
        )
        .opacity(max(0, 1 - materialOpacity) * opacity)
    }

    // MARK: - Accent indicator

    /// Context consumption ratio on 0.0 - 1.0 scale. Nil until the session has
    /// produced at least one assistant message with token usage data.
    private var contextFraction: CGFloat? {
        session.contextFraction.map { CGFloat($0) }
    }

    @ViewBuilder
    private var accentIndicator: some View {
        switch style {
        case .frost:
            // Vertical bottom-up bar: dim full-height track shows the status
            // colour at reduced opacity; a bright filled segment from the
            // bottom reflects context usage. When no context data is available
            // yet (brand-new session), fall back to the original full-height
            // solid bar so the state colour still reads at a glance.
            GeometryReader { geo in
                let radius = lerp(2.5, 1.5, proximity)
                ZStack(alignment: .bottom) {
                    if let fraction = contextFraction {
                        PulsingShape(color: activeColor.opacity(0.22), cornerRadius: radius, stretch: nudge)
                            .frame(width: barWidth, height: geo.size.height)
                        breathingBar(radius: radius)
                            .frame(width: barWidth, height: geo.size.height * fraction)
                    } else {
                        breathingBar(radius: radius)
                            .frame(width: barWidth, height: geo.size.height)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(width: barWidth)
        case .neon:
            EmptyView()
        }
    }

    /// The bright part of the bar, breathing while the session thinks.
    private func breathingBar(radius: CGFloat) -> some View {
        let isThinking = session.state == .thinking
        let breathes = isThinking && settingsStore.watcherAnimationsEnabled
        return PulsingShape(
            color: activeColor,
            cornerRadius: radius,
            opacity: breathes ? 0.65...1.0 : isThinking ? 0.65...0.65 : 0.9...0.9,
            duration: 1.8,
            isPulsing: breathes,
            stretch: nudge
        )
    }

    // MARK: - Context progress bar (Neon only)

    /// Thin horizontal progress strip at the bottom edge. Neon-exclusive - the
    /// Frost theme shows context via the vertical accent bar. Kept subtle at
    /// rest so it doesn't compete with the tile content; a soft neon glow
    /// makes it readable without a value label, matching the arcade-ish look.
    @ViewBuilder
    private var neonContextProgressBar: some View {
        if style == .neon, let fraction = contextFraction, fraction > 0 {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    Rectangle()
                        .fill(neonColor)
                        .frame(width: geo.size.width * fraction)
                        .shadow(color: neonColor.opacity(0.8), radius: 2)
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 1.5)
            .padding(.horizontal, 2)
            .padding(.bottom, 1)
            .opacity(min(1, max(0.4, Double(proximity))))
        }
    }

    // MARK: - Source icon

    @ViewBuilder
    private var sourceIcon: some View {
        if session.sourceKind != .unknown && proximity > 0.5 {
            let icon = session.sourceKind == .ide
                ? "chevron.left.forwardslash.chevron.right"
                : "terminal"
            Image(systemName: icon)
                .font(.system(size: 7.5 * scale, weight: .medium))
                .foregroundStyle(.white.opacity(0.25))
                .padding(leftSide ? .leading : .trailing, 8 * scale)
                .padding(.bottom, 4 * scale)
                .opacity(min(1, Double(proximity - 0.5) / 0.3))
        }
    }

    // MARK: - Text content

    @ViewBuilder
    private var textContent: some View {
        if proximity > 0.15 {
            if leftSide {
                Spacer(minLength: 0)
            }

            VStack(alignment: leftSide ? .trailing : .leading, spacing: 2 * scale) {
                switch displayMode {
                case .branchPriority:
                    titleRow(session.displayName)

                    Text(stateLabel)
                        .font(.system(size: 9 * scale, weight: .medium, design: fontDesign))
                        .foregroundStyle(activeColor.opacity(0.85))

                case .projectAndBranch:
                    titleRow(session.userSessionName ?? session.projectName)
                    stateRow(detail: session.visibleBranch)

                case .sessionTitle:
                    titleRow(session.titledName)
                    // The title names the work, not where it happens.
                    stateRow(detail: session.titledName == session.projectName ? session.visibleBranch : session.projectName)
                }
            }
            .opacity(textOpacity)

            if !leftSide {
                Spacer(minLength: 0)
            }
        }
    }

    /// The session's state, with where it runs next to it.
    private func stateRow(detail: String?) -> some View {
        HStack(spacing: 4 * scale) {
            Text(stateLabel)
                .font(.system(size: 9 * scale, weight: .medium, design: fontDesign))
                .foregroundStyle(activeColor.opacity(0.85))
                .layoutPriority(1)

            if let detail {
                Text("·")
                    .font(.system(size: 9 * scale, weight: .bold, design: fontDesign))
                    .foregroundStyle(.white.opacity(0.3))
                Text(detail)
                    .font(.system(size: 9 * scale, weight: .regular, design: fontDesign))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        // Reserve space for the source icon in the corner so a long detail
        // doesn't get visually chewed by it. The icon sits at bottom-leading
        // or bottom-trailing depending on the dock side, so pad the matching
        // side of this inner row.
        .padding(leftSide ? .leading : .trailing, reservedIconPadding)
    }

    /// The card's title, after the account's dot when there is one.
    @ViewBuilder
    private func titleRow(_ title: String) -> some View {
        HStack(spacing: 4 * scale) {
            if let accountColorHex, !leftSide {
                AccountDot(colorHex: accountColorHex, size: 6 * scale)
            }
            Text(title)
                .font(.system(size: 11.5 * scale, weight: .semibold, design: fontDesign))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
            // Docked on the left the text is right-aligned, so the dot sits
            // on the outer edge, after the title.
            if let accountColorHex, leftSide {
                AccountDot(colorHex: accountColorHex, size: 6 * scale)
            }
        }
    }

    // MARK: - Animations

    private func startNudge() {
        guard settingsStore.watcherAnimationsEnabled else { return }
        nudging = true
    }

    private func stopNudge() {
        nudging = false
    }
}

// MARK: - Watcher status colours and words

extension WatcherStatus {
    /// Frost colour. Done stays green; needs you is amber, yellower than the
    /// orange of working, so the two never read as one at the corner of the
    /// eye.
    var frostColor: Color {
        switch self {
        case .done: return Color(red: 0.3, green: 0.78, blue: 0.52)
        case .needsYou: return Color(red: 1.0, green: 0.80, blue: 0.28)
        case .working, .thinking: return Color(red: 0.95, green: 0.62, blue: 0.22)
        case .executing: return Color(red: 0.38, green: 0.58, blue: 0.95)
        case .subagent: return Color(red: 0.25, green: 0.85, blue: 0.85)
        case .compacting: return Color(red: 0.55, green: 0.55, blue: 0.60)
        }
    }

    /// Neon colour: the same hue, more saturated.
    var neonColor: Color {
        switch self {
        case .done: return Color(red: 0.2, green: 1.0, blue: 0.55)
        case .needsYou: return Color(red: 1.0, green: 0.86, blue: 0.1)
        case .working, .thinking: return Color(red: 1.0, green: 0.55, blue: 0.1)
        case .executing: return Color(red: 0.3, green: 0.5, blue: 1.0)
        case .subagent: return Color(red: 0.1, green: 1.0, blue: 1.0)
        case .compacting: return Color(red: 0.5, green: 0.5, blue: 0.6)
        }
    }

    /// The word on the card.
    var cardLabel: String {
        switch self {
        case .done: return String(localized: "watcher.state.done")
        case .needsYou: return String(localized: "watcher.state.needsYou")
        case .working: return String(localized: "watcher.state.working")
        case .thinking: return String(localized: "watcher.state.thinking")
        case .executing: return String(localized: "watcher.state.executing")
        case .subagent: return String(localized: "watcher.state.subagent")
        case .compacting: return String(localized: "watcher.state.compacting")
        }
    }

    /// The legend's line in Settings > Agent Watchers.
    var legendLabel: String {
        switch self {
        case .done: return String(localized: "settings.watchers.done")
        case .needsYou: return String(localized: "settings.watchers.needsYou")
        case .working: return String(localized: "settings.watchers.simple.working")
        case .thinking: return String(localized: "settings.watchers.thinking")
        case .executing: return String(localized: "settings.watchers.executing")
        case .subagent: return String(localized: "settings.watchers.subagent")
        case .compacting: return String(localized: "settings.watchers.compacting")
        }
    }
}
