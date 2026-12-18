import SwiftUI
import AppKit

/// "History: this Mac · History folders…", under an account's folder in
/// Settings > Providers.
///
/// Usage numbers come from Anthropic and already count every machine signed
/// in to the account, but History reads transcripts on disk. Someone who also
/// runs Claude Code on another machine syncs that machine's
/// `~/.claude/projects` to a folder here (rsync, Syncthing, a shared drive)
/// and adds it; the app reads it, never syncs it.
struct HistoryFoldersLine: View {
    let record: ClaudeAccountRecord

    @State private var showsSheet = false
    @State private var hovering = false

    var body: some View {
        let extras = record.historyProjectsURLs(home: ClaudeConfigDirResolver.realHome()).count - 1
        HStack(spacing: 5) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 10))
            Text(extras > 0
                 ? String(format: String(localized: "accounts.historyFolders.line.some"), extras)
                 : String(localized: "accounts.historyFolders.line.none"))
                .font(.system(size: 10))
                .lineLimit(1)
            Text("·")
            Button {
                showsSheet = true
            } label: {
                Text("accounts.historyFolders.manage")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(hovering ? DS.Palette.textPrimary : DS.Palette.textSecondary)
                    .underline(hovering)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(String(localized: "accounts.historyFolders.manage.hint"))
        }
        .foregroundStyle(DS.Palette.textTertiary)
        .sheet(isPresented: $showsSheet) {
            HistoryFoldersSheet(accountID: record.id, isPresented: $showsSheet)
        }
    }
}

/// The folders History reads for one account: its own, then the extra ones,
/// each with how many sessions it holds and when the latest moved. A missing
/// folder says so and stays listed: History reads it again once it is back.
/// Below them, any `~/.claude-*` folder that looks like another machine's
/// transcripts and that no account reads yet, offered in one click.
///
/// Opened from Settings on one account, or from the History page, which
/// lets the user pick the account (`choosesAccount`) when it adds several up.
struct HistoryFoldersSheet: View {
    @Binding var isPresented: Bool
    let choosesAccount: Bool

    @EnvironmentObject private var accountsStore: AccountsStore

    @State private var accountID: AccountID
    @State private var summaries: [String: HistoryFolderSummary] = [:]
    @State private var suggestions: [HistoryFolderSuggestion] = []
    @State private var refusal: HistoryFolderAddResult?
    @State private var summaryTask: Task<Void, Never>?

    init(accountID: AccountID, isPresented: Binding<Bool>, choosesAccount: Bool = false) {
        _accountID = State(initialValue: accountID)
        _isPresented = isPresented
        self.choosesAccount = choosesAccount
    }

    private var home: String { ClaudeConfigDirResolver.realHome() }

    private var record: ClaudeAccountRecord? { accountsStore.record(for: accountID) }

    private var folders: [URL] { record?.historyProjectsURLs(home: home) ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("accounts.historyFolders.title")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DS.Palette.textPrimary)
                    Text("accounts.historyFolders.subtitle")
                        .font(.system(size: 11))
                        .foregroundStyle(DS.Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button { isPresented = false } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.top, 18)
            .padding(.bottom, DS.Spacing.sm)

            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                if choosesAccount, accountsStore.records.count > 1 {
                    accountPicker
                }

                VStack(spacing: 4) {
                    ForEach(Array(folders.enumerated()), id: \.element.path) { index, url in
                        folderRow(url, isOwn: index == 0)
                    }
                }

                if !suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("accounts.historyFolders.found")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(DS.Palette.textSecondary)
                        ForEach(suggestions) { suggestion in
                            suggestionRow(suggestion)
                        }
                    }
                }

                Button(action: chooseFolder) {
                    Label(String(localized: "accounts.historyFolders.add"), systemImage: "folder.badge.plus")
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DS.Palette.textSecondary)

                if let refusal, let text = Self.text(for: refusal) {
                    Label(text, systemImage: "exclamationmark.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(DS.Palette.semanticWarning)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Label {
                    Text("accounts.historyFolders.note")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "info.circle")
                }
                .font(.system(size: 11))
                .foregroundStyle(DS.Palette.textTertiary)
            }
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.bottom, DS.Spacing.lg)
        }
        .frame(width: 500)
        .background(.ultraThinMaterial)
        .background(Color.black.opacity(0.55))
        .onAppear(perform: summarize)
        .onChange(of: folders) { _, _ in summarize() }
        .onDisappear { summaryTask?.cancel() }
    }

    private func folderRow(_ url: URL, isOwn: Bool) -> some View {
        let path = url.path
        let display = ClaudeConfigDirResolver.displayPath(path, home: home)
        return HStack(spacing: DS.Spacing.xs) {
            Image(systemName: summaries[path] == .missing ? "folder.badge.questionmark" : "folder.fill")
                .font(.system(size: 11))
                .foregroundStyle(summaries[path] == .missing ? DS.Palette.semanticWarning : DS.Palette.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(display)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(DS.Palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(display)
                Text(statusText(summaries[path]))
                    .font(.system(size: 10))
                    .foregroundStyle(summaries[path] == .missing ? DS.Palette.semanticWarning : DS.Palette.textTertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DS.Spacing.xs)
            if isOwn {
                Text("accounts.historyFolders.own")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(DS.Palette.textTertiary)
            } else {
                Button {
                    refusal = nil
                    accountsStore.removeHistoryFolder(path, for: accountID)
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(DS.Palette.textSecondary)
                }
                .buttonStyle(.plain)
                .help(String(localized: "accounts.historyFolders.remove"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                .fill(Color.black.opacity(0.25))
        )
    }

    /// Which account the folders go to, when the History page adds several
    /// accounts up.
    private var accountPicker: some View {
        HStack(spacing: DS.Spacing.xs) {
            Text("accounts.historyFolders.account")
                .font(.system(size: 11))
                .foregroundStyle(DS.Palette.textSecondary)
            Picker("", selection: $accountID) {
                ForEach(accountsStore.records, id: \.id) { record in
                    Text(record.name).tag(record.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            Spacer(minLength: 0)
        }
        .onChange(of: accountID) { _, _ in
            refusal = nil
            summarize()
        }
    }

    private func suggestionRow(_ suggestion: HistoryFolderSuggestion) -> some View {
        let display = ClaudeConfigDirResolver.displayPath(suggestion.path, home: home)
        return HStack(spacing: DS.Spacing.xs) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(DS.Palette.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(display)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(DS.Palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(display)
                Text(statusText(.sessions(count: suggestion.sessions, lastActivity: suggestion.lastActivity)))
                    .font(.system(size: 10))
                    .foregroundStyle(DS.Palette.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: DS.Spacing.xs)
            Button(String(localized: "accounts.historyFolders.found.add")) {
                add(suggestion.path)
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                .strokeBorder(DS.Palette.glassBorderLo, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
    }

    private func statusText(_ summary: HistoryFolderSummary?) -> String {
        switch summary {
        case .none:
            return String(localized: "accounts.historyFolders.counting")
        case .missing:
            return String(localized: "accounts.historyFolders.missing")
        case .sessions(let count, let lastActivity):
            guard count > 0 else { return String(localized: "accounts.historyFolders.empty") }
            let sessions = count == 1
                ? String(localized: "accounts.historyFolders.sessions.one")
                : String(format: String(localized: "accounts.historyFolders.sessions.many"), count)
            guard let lastActivity else { return sessions }
            return String(
                format: String(localized: "accounts.historyFolders.lastActivity"),
                sessions, lastActivity.relativeFormatted
            )
        }
    }

    static func text(for result: HistoryFolderAddResult) -> String? {
        switch result {
        case .added: return nil
        case .ownFolder: return String(localized: "accounts.historyFolders.refused.own")
        case .alreadyAdded: return String(localized: "accounts.historyFolders.refused.already")
        case .otherAccount(let name):
            return String(format: String(localized: "accounts.historyFolders.refused.other"), name)
        }
    }

    // MARK: - Actions

    /// Counts each folder's sessions and looks for folders to suggest, off
    /// the main thread: names and dates only, no transcript is opened.
    private func summarize() {
        summaryTask?.cancel()
        let urls = folders
        let records = accountsStore.records
        let home = self.home
        summaryTask = Task {
            let (found, offered) = await Task.detached(priority: .utility) {
                (
                    Dictionary(uniqueKeysWithValues: urls.map { ($0.path, SessionHistoryService.folderSummary(at: $0)) }),
                    ClaudeConfigDirScanner.historyFolderSuggestions(home: home, records: records)
                )
            }.value
            guard !Task.isCancelled else { return }
            summaries = found
            suggestions = offered
        }
    }

    private func add(_ path: String) {
        let result = accountsStore.addHistoryFolder(path, for: accountID)
        refusal = result.flatMap { Self.text(for: $0) == nil ? nil : $0 }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: home, isDirectory: true)
        panel.prompt = String(localized: "accounts.historyFolders.choose.prompt")
        panel.message = String(localized: "accounts.historyFolders.choose.message")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        add(url.path)
        NSApp.activate(ignoringOtherApps: true)
    }
}
