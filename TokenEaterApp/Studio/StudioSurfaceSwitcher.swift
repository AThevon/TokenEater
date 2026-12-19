import SwiftUI
import AppKit

/// Top strip of the Studio space -> one card per customizable surface, each
/// carrying a live miniature of that surface. Clicking a card switches the
/// editor below; the active card glows with the Studio accent.
struct StudioSurfaceSwitcher: View {
    @Binding var selection: StudioSection

    var body: some View {
        surfaceCards
    }

    /// No mode selector here: it lives in the window bar, above every space,
    /// and drives the app's live mode. Studio's thumbnails and previews render
    /// the live composition, so they follow it for free.
    private var surfaceCards: some View {
        // Four cards with their miniatures need most of the default window;
        // in a narrower one they fall back to their names alone.
        ViewThatFits(in: .horizontal) {
            cards(showsPreview: true)
            cards(showsPreview: false)
        }
    }

    private func cards(showsPreview: Bool) -> some View {
        HStack(spacing: DS.Spacing.sm) {
            ForEach(StudioSection.allCases, id: \.rawValue) { surface in
                StudioSurfaceCard(surface: surface, isActive: surface == selection, showsPreview: showsPreview) {
                    guard selection != surface else { return }
                    withAnimation(DS.Motion.springSnap) {
                        selection = surface
                    }
                }
            }
        }
    }
}

// MARK: - Card

private struct StudioSurfaceCard: View {
    let surface: StudioSection
    let isActive: Bool
    let showsPreview: Bool
    let action: () -> Void

    @State private var isHovering = false

    /// What a card with its miniature needs: the hint's words whole next to
    /// it. Below that the switcher drops the miniatures.
    private static let previewCardWidth: CGFloat = 196

    var body: some View {
        // Same card language as the Monitoring tiles: panel fill + material,
        // a faint accent wash, an accent-tinted hairline that strengthens on
        // active / hover, and a plain depth shadow. No coloured glow halo, so
        // the Studio reads as the same app as the Stats page.
        let accent = DS.Palette.accentStudio
        let strokeOpacity = isActive ? 0.45 : (isHovering ? 0.30 : 0.12)
        let washOpacity = isActive ? 0.12 : (isHovering ? 0.07 : 0.04)

        Button(action: action) {
            // The name has the card's whole width, the miniature sits under
            // it: side by side, the fourth surface left the names one letter.
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                HStack(spacing: DS.Spacing.xs) {
                    Image(systemName: surface.iconName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isActive ? accent : DS.Palette.textTertiary)
                    Text(surface.label)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isActive ? DS.Palette.textPrimary : DS.Palette.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                if showsPreview {
                    HStack(alignment: .top, spacing: DS.Spacing.xs) {
                        Text(surface.hint)
                            .font(DS.Typography.micro)
                            .foregroundStyle(DS.Palette.textTertiary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        preview
                            .frame(width: 100, height: 56)
                            .allowsHitTesting(false)
                    }
                }
            }
            .padding(DS.Spacing.sm)
            .frame(
                minWidth: showsPreview ? Self.previewCardWidth : nil,
                idealWidth: showsPreview ? Self.previewCardWidth : nil,
                maxWidth: .infinity,
                alignment: showsPreview ? .leading : .center
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                        .fill(DS.Palette.bgPanel.opacity(0.92))
                        .dsShadow(isActive || isHovering ? DS.Shadow.lift : DS.Shadow.subtle)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                    RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                        .fill(LinearGradient(colors: [accent.opacity(washOpacity), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .stroke(accent.opacity(strokeOpacity), lineWidth: 1)
            )
        }
        .buttonStyle(CardPressStyle(isHovered: isHovering, accent: accent, cornerRadius: DS.Radius.card))
        .help(showsPreview ? "" : surface.hint)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
        .onHover { hovering in
            withAnimation(DS.Motion.springSnap) { isHovering = hovering }
        }
    }

    @ViewBuilder
    private var preview: some View {
        switch surface {
        case .dashboard: StudioDashboardThumbnail()
        case .popover: StudioPopoverThumbnail()
        case .menuBar: StudioMenuBarThumbnail()
        case .themes:  StudioThemesThumbnail()
        }
    }
}

// MARK: - Live thumbnails

/// Miniature of the real popover -> renders the production view scaled down,
/// clipped to the card and faded out at the bottom. Non-interactive.
private struct StudioPopoverThumbnail: View {
    var body: some View {
        Color.clear
            .overlay(alignment: .top) {
                MenuBarPopoverView()
                    .fixedSize()
                    .scaleEffect(0.36, anchor: .top)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .white, location: 0),
                        .init(color: .white, location: 0.6),
                        .init(color: .white.opacity(0), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
    }
}

/// Miniature of the menu bar item -> same pixels as the status bar, rendered
/// through the shared `RenderData.live` path, on a simulated dark menu bar.
private struct StudioMenuBarThumbnail: View {
    @EnvironmentObject private var usageStore: UsageStore
    @EnvironmentObject private var providersStore: ProvidersStore
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var vendorStatusStore: VendorStatusStore
    @EnvironmentObject private var accountsStore: AccountsStore
    /// The thumbnail draws every running account's numbers.
    @StateObject private var accountStores = UsageStoresObserver()
    /// And every other provider's.
    @StateObject private var providerStores = MenuBarProvidersObserver()

    var body: some View {
        let data = MenuBarRenderer.RenderData.live(
            usage: usageStore,
            theme: themeStore,
            settings: settingsStore,
            vendor: vendorStatusStore,
            providers: providersStore,
            accounts: accountsStore
        )
        // Same RenderData as the real status item -> `render(_:)` is the
        // memoized path shared with StatusBarController, so this is a cache
        // hit almost every time instead of a fresh synchronous raster, and
        // it shows the outage badge faithfully.
        let image = MenuBarRenderer.render(data)
        return ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: NSColor(red: 0.13, green: 0.13, blue: 0.14, alpha: 1)))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(.white.opacity(0.08), lineWidth: 0.5)
                )
                .frame(height: 30)
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: 96, maxHeight: 18)
        }
        .environment(\.colorScheme, .dark)
        .followingAccountStores(accountStores, accounts: accountsStore, accountList: settingsStore.claudeAccounts)
        .followingProviderStores(providerStores, providers: providersStore)
    }
}

/// Miniature of the active theme -> three small gauge rings (normal / warning
/// / critical) over a single pacing gradient bar, mirroring the editor's live
/// preview so the switcher card reads as the same language.
private struct StudioThemesThumbnail: View {
    @EnvironmentObject private var themeStore: ThemeStore

    var body: some View {
        let theme = themeStore.current
        let thresholds = themeStore.thresholds
        return VStack(spacing: 9) {
            HStack(spacing: 10) {
                ring(pct: 32, color: theme.gaugeColor(for: 32, thresholds: thresholds))
                ring(pct: 71, color: theme.gaugeColor(for: 71, thresholds: thresholds))
                ring(pct: 94, color: theme.gaugeColor(for: 94, thresholds: thresholds))
            }
            HStack(spacing: 0) {
                segment(theme.pacingColor(for: .chill))
                segment(theme.pacingColor(for: .onTrack))
                segment(theme.pacingColor(for: .warning))
                segment(theme.pacingColor(for: .hot))
            }
            .frame(height: 5)
            .clipShape(Capsule())
        }
    }

    private func ring(pct: Int, color: Color) -> some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.10), lineWidth: 3)
            Circle()
                .trim(from: 0, to: CGFloat(min(max(pct, 0), 100)) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 22, height: 22)
    }

    private func segment(_ color: Color) -> some View {
        Rectangle()
            .fill(color)
            .frame(maxWidth: .infinity)
    }
}

/// Miniature of the home page's block order, drawn from the same wireframes
/// the editor rows use, so the strip and the list show one drawing at two
/// sizes rather than two drawings that can disagree.
///
/// Not a scaled render of the real dashboard: that view owns history and
/// insight stores and warms a scan on appear, so a live thumbnail would do
/// real work every time Studio opened.
private struct StudioDashboardThumbnail: View {
    @EnvironmentObject private var settingsStore: SettingsStore

    var body: some View {
        // `Color.clear` is the sizing layer, the stack is an overlay on it, and
        // the whole thing is clipped: five blocks at their natural heights add
        // up to more than this card, so without it the list drove the card's
        // height and spilled out of the top and bottom. Same shape as the
        // popover thumbnail next to it.
        Color.clear
            .overlay(alignment: .top) {
                VStack(spacing: 2.5) {
                    ForEach(settingsStore.dashboardComposition.entries) { entry in
                        BlockWireframe(block: entry.block)
                            .frame(height: entry.block == .hero ? 18 : 11)
                            .opacity(entry.isHidden ? 0.25 : 1)
                    }
                }
                .padding(9)
            }
            .clipped()
    }
}
