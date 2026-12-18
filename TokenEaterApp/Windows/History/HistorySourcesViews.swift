import SwiftUI

/// What the History page knows about where its sessions come from: the
/// folders that look like another machine's transcripts and that no account
/// reads yet, and the History folders sheet it opens. Owned by `HistoryView`
/// for as long as the page is on screen; nothing here runs once it is gone.
@MainActor
final class HistorySourcesModel: ObservableObject {
    @Published private(set) var suggestions: [HistoryFolderSuggestion] = []
    @Published var showsSheet = false
    @Published private(set) var sheetAccount: AccountID = .main
    @Published private(set) var sheetChoosesAccount = false

    private var scanTask: Task<Void, Never>?

    /// Lists the home's `~/.claude-*` folders off the main thread, names and
    /// dates only (`ClaudeConfigDirScanner.historyFolderSuggestions`). Called
    /// when the page appears and when the accounts change, never on a timer.
    func scan(records: [ClaudeAccountRecord]) {
        scanTask?.cancel()
        let home = ClaudeConfigDirResolver.realHome()
        scanTask = Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                ClaudeConfigDirScanner.historyFolderSuggestions(home: home, records: records)
            }.value
            guard !Task.isCancelled, let self else { return }
            if self.suggestions != found { self.suggestions = found }
        }
    }

    func stop() {
        scanTask?.cancel()
        scanTask = nil
    }

    func presentSheet(for target: (account: AccountID, picks: Bool)) {
        sheetAccount = target.account
        sheetChoosesAccount = target.picks
        showsSheet = true
    }
}

/// "This Mac + 1 folder", in the History toolbar: where the page reads its
/// sessions, and the way to the History folders sheet. Always there while
/// Claude is on screen, so a user who already has some History still finds it.
struct HistorySourcesButton: View {
    let extraFolders: Int
    let hasSuggestion: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "folder")
                    .font(.system(size: 10, weight: .medium))
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                if hasSuggestion {
                    Circle()
                        .fill(DS.Palette.accentHistory)
                        .frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(hovering ? DS.Palette.textPrimary : DS.Palette.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(DS.Palette.glassFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(DS.Palette.glassBorderLo, lineWidth: 1)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(String(localized: "history.sources.hint"))
    }

    private var label: String {
        switch extraFolders {
        case 0: return String(localized: "history.sources.thisMac")
        case 1: return String(localized: "history.sources.plusOne")
        default: return String(format: String(localized: "history.sources.plusMany"), extraFolders)
        }
    }
}

/// The offer above the chart: a folder found that looks like another
/// machine's transcripts, or a nudge when a long range holds only a few
/// sessions. Either can be waved away.
struct HistorySourcesNudgeBanner: View {
    let nudge: HistorySources.Nudge
    let onAdd: (HistoryFolderSuggestion) -> Void
    let onManage: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(DS.Palette.accentHistory)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(DS.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: DS.Spacing.xs)
            switch nudge {
            case .suggestion(let suggestion):
                Button(String(localized: "history.nudge.found.add")) { onAdd(suggestion) }
                    .controlSize(.small)
            case .fewSessions:
                Button(String(localized: "history.nudge.manage"), action: onManage)
                    .controlSize(.small)
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(DS.Palette.textTertiary)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "history.nudge.dismiss"))
        }
        .padding(.horizontal, DS.Spacing.md)
        .padding(.vertical, DS.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsGlass(radius: DS.Radius.card)
    }

    private var icon: String {
        switch nudge {
        case .suggestion: return "sparkle.magnifyingglass"
        case .fewSessions: return "desktopcomputer.and.arrow.down"
        }
    }

    private var message: String {
        switch nudge {
        case .suggestion(let suggestion):
            return String(
                format: String(localized: "history.nudge.found"),
                ClaudeConfigDirResolver.displayPath(suggestion.path, home: ClaudeConfigDirResolver.realHome()),
                HistorySourcesText.sessions(suggestion.sessions)
            )
        case .fewSessions:
            return String(localized: "history.nudge.few")
        }
    }
}

/// The empty page's way out: add the folder found, or open the sheet.
struct HistoryEmptySourcesPrompt: View {
    let suggestion: HistoryFolderSuggestion?
    let onAdd: (HistoryFolderSuggestion) -> Void
    let onManage: () -> Void

    var body: some View {
        VStack(spacing: DS.Spacing.xs) {
            if let suggestion {
                Text(String(
                    format: String(localized: "history.empty.found"),
                    ClaudeConfigDirResolver.displayPath(suggestion.path, home: ClaudeConfigDirResolver.realHome()),
                    HistorySourcesText.sessions(suggestion.sessions)
                ))
                .font(DS.Typography.label)
                .foregroundStyle(DS.Palette.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
                HStack(spacing: DS.Spacing.xs) {
                    Button(String(localized: "history.empty.found.add")) { onAdd(suggestion) }
                        .buttonStyle(.borderedProminent)
                        .tint(DS.Palette.accentHistory)
                    Button(String(localized: "history.nudge.manage"), action: onManage)
                }
                .controlSize(.small)
            } else {
                Text("history.empty.remote")
                    .font(DS.Typography.label)
                    .foregroundStyle(DS.Palette.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
                Button(String(localized: "history.nudge.manage"), action: onManage)
                    .controlSize(.small)
            }
        }
        .padding(.top, DS.Spacing.xs)
    }
}

/// Shown over the chart while a load parses many transcripts, typically a
/// History folder just added: how far it is, rather than an empty page.
struct HistoryParseProgressBox: View {
    let progress: HistoryParseProgress.Snapshot

    var body: some View {
        VStack(spacing: 8) {
            Text(String(format: String(localized: "history.progress.title"), Int((progress.fraction * 100).rounded(.down))))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DS.Palette.textPrimary)
                .monospacedDigit()
            ProgressView(value: progress.fraction)
                .progressViewStyle(.linear)
                .tint(DS.Palette.accentHistory)
                .frame(width: 220)
            Text("history.progress.subtitle")
                .font(.system(size: 10))
                .foregroundStyle(DS.Palette.textTertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 22)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(DS.Palette.bgElevated)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(DS.Palette.glassBorderLo, lineWidth: 1)
                )
        )
    }
}

enum HistorySourcesText {
    /// "1 session", "1240 sessions", the sheet's own words.
    static func sessions(_ count: Int) -> String {
        count == 1
            ? String(localized: "accounts.historyFolders.sessions.one")
            : String(format: String(localized: "accounts.historyFolders.sessions.many"), count)
    }
}
