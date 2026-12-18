import SwiftUI
import AppKit

struct OverlayView: View {
    @EnvironmentObject var sessionStore: SessionStore
    @EnvironmentObject var settingsStore: SettingsStore
    @EnvironmentObject var overlayState: OverlayState

    @GestureState private var dragDelta: CGFloat = 0
    @State private var contentOffset: CGFloat = 0

    private var scale: CGFloat { CGFloat(settingsStore.overlayScale) }
    private var expandedHeight: CGFloat { 40 * scale }
    private var baseSpacing: CGFloat { 6 * scale }
    private var leftSide: Bool { overlayState.leftSide }

    /// While a context menu is open the overlay renders the snapshot taken at
    /// open time, so the 2s scan republish can't reshuffle the rows (or
    /// rebuild the menu) mid-tracking. Live data otherwise.
    private var displayedSessions: [ClaudeSession] {
        overlayState.frozenSessions ?? sessionStore.overlaySessions
    }

    var body: some View {
        VStack(alignment: leftSide ? .leading : .trailing, spacing: 4) {
            ForEach(Array(displayedSessions.enumerated()), id: \.element.id) { index, session in
                let prox = proximity(for: index, in: displayedSessions)

                SessionTraitView(
                    session: session,
                    proximity: prox,
                    scale: scale,
                    leftSide: leftSide,
                    accountColorHex: accountColorHex(for: session)
                ) {
                    teleportToSession(session)
                }
                .animation(
                    .interactiveSpring(response: 0.18, dampingFraction: 0.78),
                    value: prox
                )
                .overlay(
                    WatcherContextMenuCatcher(
                        session: session,
                        onJump: { teleportToSession(session) },
                        onHide: {
                            endMenuFreeze()
                            sessionStore.hideSession(id: session.id)
                        },
                        onMenuOpen: { beginMenuFreeze(for: session) },
                        onMenuClose: { endMenuFreeze() }
                    )
                )
            }
        }
        .padding(.vertical, 12)
        .padding(leftSide ? .leading : .trailing, 8)
        .offset(y: contentOffset + dragDelta)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: leftSide ? .leading : .trailing)
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 10)
                .updating($dragDelta) { value, state, _ in
                    state = value.translation.height
                }
                .onEnded { value in
                    let maxOffset = overlayState.windowHeight / 2 - 50
                    withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.8)) {
                        contentOffset += value.translation.height
                        contentOffset = max(-maxOffset, min(maxOffset, contentOffset))
                    }
                    overlayState.contentOffset = contentOffset
                }
        )
    }

    /// The session's account colour once two Claude accounts run, so a
    /// watcher says which login it is spending. Nil below that: one account
    /// needs no marking, and the cards stay as they were.
    private func accountColorHex(for session: ClaudeSession) -> String? {
        guard settingsStore.showsAccountMarkers else { return nil }
        return settingsStore.claudeAccount(session.account ?? .main)?.colorHex
    }

    // MARK: - Dock-like proximity

    private func proximity(for index: Int, in sessions: [ClaudeSession]) -> CGFloat {
        // Menu open -> hover state is pinned: the card that owns the menu
        // stays fully expanded, its neighbours hold the base hover expansion,
        // regardless of where the cursor travels (it is on the menu).
        if let menuId = overlayState.contextMenuSessionId {
            return sessions[index].id == menuId ? 1.0 : 0.75
        }

        // Expand only while the controller has the mouse (#271). That is the
        // same area that captures clicks, so the cards never open over a spot
        // where clicks still go to the app underneath.
        guard overlayState.hoverActive, let cursor = overlayState.cursorInWindow else { return 0 }

        let wWidth = overlayState.windowWidth
        let count = sessions.count
        let actualHeight = overlayState.windowHeight
        let totalHeight = CGFloat(count) * expandedHeight + CGFloat(max(0, count - 1)) * baseSpacing
        let startY = (actualHeight - totalHeight) / 2 + contentOffset + dragDelta

        // Horizontal factor: visual expansion is tied to the controller's
        // active hover zone. While inactive the user needs to reach the
        // (possibly tiny) enter strip to trigger expansion; once active the
        // expansion persists across the larger exit zone so the user can
        // pin a session without pixel-hunting.
        let hActivationZone = max(overlayState.activationZone, 20)
        let hDistance = leftSide ? cursor.x : (wWidth - cursor.x)
        guard hDistance < hActivationZone else { return 0 }
        let rawH = 1 - (hDistance / hActivationZone)
        let hFactor = min(1, rawH * 3.0)

        let base: CGFloat = 0.75 * hFactor

        // Without dock effect: all cards expand uniformly
        guard settingsStore.overlayDockEffect else { return base }

        // Subtle dock bonus: closest item gets a small extra
        let itemCenterY = startY + CGFloat(index) * (expandedHeight + baseSpacing) + expandedHeight / 2
        let vDistance = abs(itemCenterY - cursor.y)
        let range: CGFloat = 120
        let bonus: CGFloat = 0.12

        if vDistance < range {
            let vFactor = (1 + cos(vDistance / range * .pi)) / 2
            return min(1, base + bonus * vFactor * hFactor)
        }

        return base
    }

    // MARK: - Context menu freeze (#247)

    /// Pin the overlay while the menu tracks: snapshot the rendered sessions
    /// and record which card owns the menu so `proximity` keeps it expanded.
    private func beginMenuFreeze(for session: ClaudeSession) {
        overlayState.frozenSessions = sessionStore.overlaySessions
        overlayState.contextMenuSessionId = session.id
    }

    private func endMenuFreeze() {
        guard overlayState.contextMenuSessionId != nil else { return }
        overlayState.frozenSessions = nil
        overlayState.contextMenuSessionId = nil
    }

    // MARK: - Teleport

    private func teleportToSession(_ session: ClaudeSession) {
        guard let pid = session.processPid else { return }
        let launch = session.launch
        DispatchQueue.global(qos: .userInitiated).async {
            let processes = ProcessResolver.findClaudeProcesses()
            if let process = processes.first(where: { $0.pid == pid }) {
                ProcessResolver.activateTerminal(for: process, launch: launch)
            }
        }
    }
}
