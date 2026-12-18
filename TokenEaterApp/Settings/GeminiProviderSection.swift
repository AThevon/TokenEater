import SwiftUI

/// What the Gemini card says beyond its connection: which of its two ways in
/// TokenEater reads (`GeminiUsageSource.lastKnownSource`), and, for a Code
/// Assist licence, the Google Cloud project its quota is billed to. A GUI
/// app does not see the shell's `GOOGLE_CLOUD_PROJECT`, so the project is
/// set here; empty lets Code Assist answer with its own.
struct GeminiProviderSection: View {
    @ObservedObject var store: ProviderUsageStore

    @EnvironmentObject private var themeStore: ThemeStore

    @State private var project = GeminiUsageSource.storedCloudProject() ?? ""
    @FocusState private var editingProject: Bool

    private var source: GeminiUsageSource? { store.usageSource as? GeminiUsageSource }

    var body: some View {
        // From memory: the store reads the login off the main actor.
        let kind = source?.lastKnownSource
        VStack(alignment: .leading, spacing: 6) {
            Label(via(kind), systemImage: kind == .codeAssist ? "building.2" : "terminal")
                .font(.system(size: 11))
                .foregroundStyle(DS.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if kind == .codeAssist {
                projectField
            }
        }
    }

    private func via(_ kind: GeminiSourceKind?) -> String {
        switch kind {
        case .antigravity?: return String(localized: "gemini.card.via.antigravity")
        case .codeAssist?: return String(localized: "gemini.card.via.codeAssist")
        case nil: return String(localized: "gemini.card.via.none")
        }
    }

    private var projectField: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("gemini.card.project.title")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DS.Palette.textPrimary)
                TextField(String(localized: "gemini.card.project.placeholder"), text: $project)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(maxWidth: 220)
                    .focused($editingProject)
                    .onSubmit(commit)
            }
            Text("gemini.card.project.hint")
                .font(.system(size: 10))
                .foregroundStyle(DS.Palette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: editingProject) { _, editing in
            if !editing { commit() }
        }
        .onDisappear(perform: commit)
    }

    /// Saves the project and reads again with it, once it actually changed.
    private func commit() {
        let trimmed = project.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (GeminiUsageSource.storedCloudProject() ?? "") else { return }
        GeminiUsageSource.storeCloudProject(trimmed)
        project = trimmed
        store.handleAuthChange()
        let thresholds = themeStore.thresholds
        Task { await store.refresh(thresholds: thresholds, force: true) }
    }
}
