import SwiftUI
import AppKit

/// The Settings card of a custom source the user added: the same card as
/// any provider's (switch, mark, status), with what a file-fed source needs
/// instead of a login: where its file is, the prompt again, the folder in
/// Finder, a rename, and Remove, which says the file stays.
struct CustomSourceCard: View {
    @ObservedObject var store: ProviderUsageStore
    let record: CustomSourceRecord
    let lockedReason: String

    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var customSourcesStore: CustomSourcesStore

    @State private var isChecking = false
    @State private var result: ConnectionTestResult?
    @State private var confirmsRemove = false
    @State private var editsDetails = false
    @State private var copiedPrompt = false

    private var id: ProviderID { record.id }
    private var isTracked: Bool { settingsStore.isProviderEnabled(id) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            ProviderTrackingSwitch(provider: id, isOn: isTracked) { enabled in
                ProviderCard(
                    provider: id,
                    name: store.descriptor.displayName,
                    isEnabled: isTracked,
                    isLive: isTracked && store.sourceProblem == nil && store.lastReading != nil
                        && store.lateSince() == nil,
                    status: status,
                    lockedReason: lockedReason,
                    enabled: enabled
                ) {
                    // There is no connection to check: it reads a file.
                    providerCheckButton(isRunning: isChecking, title: "customSource.card.readNow", action: check)
                } footer: {
                    footer
                }
            }
            ProviderResultLine(message: result?.message, success: result?.success ?? false)
        }
        .alert(
            String(format: String(localized: "customSource.remove.title"), record.displayName),
            isPresented: $confirmsRemove
        ) {
            Button(String(localized: "customSource.remove.confirm"), role: .destructive) {
                customSourcesStore.remove(id)
            }
            Button(String(localized: "customSource.remove.cancel"), role: .cancel) {}
        } message: {
            Text(String(format: String(localized: "customSource.remove.message"),
                        customSourcesStore.displayPath(for: record)))
        }
        .sheet(isPresented: $editsDetails) {
            CustomSourceDetailsSheet(record: record, isPresented: $editsDetails)
        }
    }

    // MARK: - Status

    private var status: String {
        if store.sourceProblem != nil {
            return String(localized: "customSource.status.problem")
        }
        guard let updated = store.lastUpdate, store.lastReading != nil else {
            return String(localized: "customSource.status.reading")
        }
        let when = String(format: String(localized: "customSource.status.updated"),
                          updated.formatted(.relative(presentation: .named)))
        var parts = [store.lateSince() != nil ? String(localized: "customSource.status.late")
                                              : String(localized: "customSource.status.live"), when]
        if let plan = ProviderConnectionSummary.planLabel(store.plan) { parts.append(plan) }
        return parts.joined(separator: " · ")
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let problem = store.sourceProblem {
                Label {
                    Text(problem).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.system(size: 11))
                .foregroundStyle(DS.Palette.semanticWarning)
            }
            HStack(spacing: 6) {
                Image(systemName: "doc.text")
                    .font(.system(size: 10))
                    .foregroundStyle(DS.Palette.textTertiary)
                Text(customSourcesStore.displayPath(for: record))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(DS.Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            HStack(spacing: DS.Spacing.sm) {
                footerLink(
                    copiedPrompt ? "customSource.card.promptCopied" : "customSource.card.copyPrompt",
                    symbol: copiedPrompt ? "checkmark" : "doc.on.doc",
                    action: copyPrompt
                )
                footerLink("customSource.card.showInFinder", symbol: "folder", action: showInFinder)
                footerLink("customSource.card.edit", symbol: "pencil") { editsDetails = true }
                Spacer(minLength: 0)
                footerLink("customSource.card.remove", symbol: "trash") { confirmsRemove = true }
            }
        }
        .padding(.top, 2)
    }

    private func footerLink(_ key: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(key, systemImage: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(DS.Palette.textSecondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func check() {
        isChecking = true
        result = nil
        Task {
            result = await store.testConnection()
            await store.refresh(force: true)
            isChecking = false
        }
    }

    private func copyPrompt() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(customSourcesStore.prompt(for: record), forType: .string)
        copiedPrompt = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copiedPrompt = false }
    }

    private func showInFinder() {
        let file = customSourcesStore.fileURL(for: record)
        if FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            customSourcesStore.paths.ensureSourcesFolder()
            NSWorkspace.shared.open(customSourcesStore.paths.sources)
        }
    }
}

/// A source the guided screen is still waiting on: no card yet, a quiet row
/// that says what it waits for and takes the user back to the screen.
struct PendingCustomSourceRow: View {
    let record: CustomSourceRecord
    let onContinue: () -> Void

    @EnvironmentObject private var customSourcesStore: CustomSourcesStore

    @State private var result: CustomSourceReadResult = .invalid([.missing])
    @State private var confirmsRemove = false

    var body: some View {
        HStack(spacing: DS.Spacing.xs) {
            ProviderGlyphMark(glyph: ProviderDescriptor.customSource(record).glyph, size: 16)
                .foregroundStyle(DS.Palette.textSecondary)
                .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(record.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DS.Palette.textPrimary)
                Text(statusKey)
                    .font(.system(size: 11))
                    .foregroundStyle(result.document != nil ? DS.Palette.semanticSuccess : DS.Palette.textSecondary)
            }
            Spacer(minLength: DS.Spacing.xs)
            Button {
                confirmsRemove = true
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .foregroundStyle(DS.Palette.textTertiary)
            }
            .buttonStyle(.plain)
            .help(String(localized: "customSource.card.remove"))
            Button(action: onContinue) {
                Text("customSource.pending.continue")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DS.Palette.textPrimary.opacity(0.85))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(
                        Capsule().fill(Color.white.opacity(0.08))
                            .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1))
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(DS.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .foregroundStyle(Color.white.opacity(0.11))
        )
        .onAppear(perform: reload)
        .onReceive(customSourcesStore.fileChanges) { slugs in
            if slugs.contains(record.slug) { reload() }
        }
        .alert(
            String(format: String(localized: "customSource.remove.title"), record.displayName),
            isPresented: $confirmsRemove
        ) {
            Button(String(localized: "customSource.remove.confirm"), role: .destructive) {
                customSourcesStore.remove(record.id)
            }
            Button(String(localized: "customSource.remove.cancel"), role: .cancel) {}
        } message: {
            Text(String(format: String(localized: "customSource.remove.message"),
                        customSourcesStore.displayPath(for: record)))
        }
    }

    private var statusKey: LocalizedStringKey {
        switch result {
        case .valid: return "customSource.pending.ready"
        case .invalid(let issues) where issues == [.missing]: return "customSource.pending.waiting"
        case .invalid: return "customSource.pending.problem"
        }
    }

    private func reload() {
        result = customSourcesStore.read(record)
    }
}
