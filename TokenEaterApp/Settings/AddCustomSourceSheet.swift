import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// "Add your own source", in three steps.
///
/// 1. Name it: a name, a mark, and what kind of tool it is (which tunes the
///    prompt), plus anything the agent should know.
/// 2. Hand it to your agent: the prompt, ready to copy, or the way to do it
///    by hand (the format, a sample file, the folder).
/// 3. Waiting for your file: the file is checked live as it lands, each
///    check ticking on its own, any problem named with its field; once it is
///    right, a preview and Add.
///
/// The source exists as a pending record from step 2 on, so the user can
/// close the sheet while the agent works and come back from its row in
/// Settings. Nothing joins the menu bar before Add.
struct AddCustomSourceSheet: View {
    @Binding var isPresented: Bool
    /// A pending source to pick up again, at its file step.
    var resuming: ProviderID?

    @EnvironmentObject private var customSourcesStore: CustomSourcesStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var themeStore: ThemeStore

    private enum Step: Int, Equatable {
        case name = 1
        case prompt = 2
        case file = 3
    }

    @State private var step: Step = .name
    @State private var recordID: ProviderID?

    // Step 1
    @State private var name = ""
    @State private var icon: CustomSourceIcon = .initial
    @State private var pickedImage: URL?
    @State private var kind: CustomSourceKind = .cli
    @State private var note = ""

    // Step 2
    @State private var copied = false
    @State private var sampleRefused = false

    // Step 3
    @State private var result: CustomSourceReadResult = .invalid([.missing])
    @State private var checkedAt = Date()

    private var record: CustomSourceRecord? {
        recordID.flatMap { customSourcesStore.record(for: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch step {
            case .name: nameStep.transition(.opacity)
            case .prompt: promptStep.transition(.opacity)
            case .file: fileStep.transition(.opacity)
            }
        }
        .frame(width: 560)
        .background(.ultraThinMaterial)
        .background(Color.black.opacity(0.55))
        .animation(DS.Motion.easeOut, value: step)
        .onAppear(perform: resume)
        .onReceive(customSourcesStore.fileChanges) { slugs in
            guard let record, slugs.contains(record.slug) else { return }
            reload()
        }
    }

    // MARK: - Header and footer

    private func header(title: String, subtitle: String) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    ProviderGlyphMark(glyph: previewGlyph, size: 14)
                        .foregroundStyle(DS.Palette.accentSettings)
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DS.Palette.textPrimary)
                    Spacer(minLength: DS.Spacing.xs)
                    stepDots
                }
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(DS.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                isPresented = false
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .padding(.leading, DS.Spacing.xs)
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.top, 18)
        .padding(.bottom, DS.Spacing.sm)
    }

    private var stepDots: some View {
        HStack(spacing: 4) {
            ForEach(1...3, id: \.self) { index in
                Capsule()
                    .fill(index == step.rawValue ? DS.Palette.accentSettings : Color.white.opacity(index < step.rawValue ? 0.35 : 0.12))
                    .frame(width: index == step.rawValue ? 14 : 6, height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: String(localized: "customSource.sheet.stepOf"), step.rawValue, 3))
    }

    private func footer<Leading: View, Trailing: View>(
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: DS.Spacing.xs) {
            leading()
            Spacer()
            trailing()
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.02))
        .overlay(Rectangle().fill(DS.Palette.glassBorderLo).frame(height: 1), alignment: .top)
    }

    private func quietButton(_ key: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(key)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DS.Palette.textSecondary)
                .padding(.horizontal, DS.Spacing.sm)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func sectionLabel(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(DS.Typography.micro)
            .tracking(1.2)
            .textCase(.uppercase)
            .foregroundStyle(DS.Palette.textTertiary)
    }

    private var listBackground: some View {
        RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
            .fill(Color.black.opacity(0.25))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .stroke(DS.Palette.glassBorderLo, lineWidth: 1)
            )
    }

    private var shownName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "customSource.sheet.name.fallback") : trimmed
    }

    private var previewGlyph: ProviderGlyphShape {
        switch icon {
        case .symbol(let symbol): return .symbol(symbol)
        case .image(let file): return .image(file: file)
        case .initial:
            // The typed name's letter, "?" until there is one.
            return pickedImage == nil ? .initial(ProviderDescriptor.initial(of: name)) : .symbol("photo")
        }
    }

    // MARK: - Step 1: name

    private var canContinueFromName: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var nameStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            header(
                title: String(localized: "customSource.sheet.name.title"),
                subtitle: String(localized: "customSource.sheet.name.subtitle")
            )

            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                VStack(alignment: .leading, spacing: 6) {
                    sectionLabel("customSource.sheet.name.label")
                    TextField(String(localized: "customSource.sheet.name.placeholder"), text: $name)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13))
                        .onSubmit { if canContinueFromName { goToPrompt() } }
                    Text(String(format: String(localized: "customSource.sheet.name.file"),
                                customSourcesStore.paths.display(customSourcesStore.paths.file(
                                    for: customSourcesStore.proposedSlug(for: name, excluding: recordID)))))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(DS.Palette.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                VStack(alignment: .leading, spacing: 6) {
                    sectionLabel("customSource.sheet.mark.label")
                    CustomSourceMarkPicker(name: name, icon: $icon, pickedImage: $pickedImage)
                }

                VStack(alignment: .leading, spacing: 6) {
                    sectionLabel("customSource.sheet.kind.label")
                    VStack(spacing: 4) {
                        ForEach(CustomSourceKind.allCases) { option in
                            KindRow(kind: option, isSelected: option == kind) { kind = option }
                        }
                    }
                    .padding(6)
                    .background(listBackground)
                }

                VStack(alignment: .leading, spacing: 6) {
                    sectionLabel("customSource.sheet.note.label")
                    TextField(String(localized: "customSource.sheet.note.placeholder"), text: $note, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .lineLimit(1...3)
                }
            }
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.bottom, DS.Spacing.md)

            footer {
                EmptyView()
            } trailing: {
                quietButton("customSource.sheet.cancel") { cancelFromName() }
                SheetPrimaryButton(
                    title: String(localized: "customSource.sheet.next"),
                    isBusy: false,
                    isEnabled: canContinueFromName,
                    action: goToPrompt
                )
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: - Step 2: prompt

    private var promptStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            header(
                title: String(localized: "customSource.sheet.prompt.title"),
                subtitle: String(format: String(localized: "customSource.sheet.prompt.subtitle"), shownName)
            )

            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                Button(action: copyPrompt) {
                    HStack(spacing: 8) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc.fill")
                            .font(.system(size: 13, weight: .semibold))
                        Text(copied ? "customSource.sheet.prompt.copied" : "customSource.sheet.prompt.copy")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(Color.black.opacity(0.85))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                            .fill(DS.Palette.brandPrimary)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .animation(DS.Motion.easeOut, value: copied)

                ScrollView(.vertical) {
                    Text(prompt)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(DS.Palette.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(height: 220)
                .background(listBackground)

                VStack(alignment: .leading, spacing: 6) {
                    sectionLabel("customSource.sheet.diy.label")
                    Text("customSource.sheet.diy.text")
                        .font(.system(size: 11))
                        .foregroundStyle(DS.Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: DS.Spacing.md) {
                        if let guide = CustomSourceLinks.guide {
                            Link(destination: guide) {
                                Label(String(localized: "customSource.sheet.diy.format"), systemImage: "book")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(DS.Palette.textSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                        diyButton("customSource.sheet.diy.sample", symbol: "wand.and.stars", action: createSample)
                        diyButton("customSource.sheet.diy.folder", symbol: "folder", action: openFolder)
                    }
                    if sampleRefused {
                        Text("customSource.sheet.diy.sampleExists")
                            .font(.system(size: 10))
                            .foregroundStyle(DS.Palette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.bottom, DS.Spacing.md)

            footer {
                EmptyView()
            } trailing: {
                quietButton("customSource.sheet.back") { step = .name }
                SheetPrimaryButton(
                    title: String(localized: "customSource.sheet.prompt.next"),
                    isBusy: false,
                    isEnabled: true
                ) {
                    reload()
                    step = .file
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func diyButton(_ key: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(key, systemImage: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(DS.Palette.textSecondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var prompt: String {
        guard let record else { return "" }
        return customSourcesStore.prompt(for: record)
    }

    // MARK: - Step 3: file

    private var document: CustomSourceDocument? { result.document }

    private var canAdd: Bool { document?.hasNumbers == true }

    private var fileStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            header(
                title: String(format: String(localized: "customSource.sheet.file.title"), shownName),
                subtitle: String(localized: "customSource.sheet.file.subtitle")
            )

            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                if let record {
                    CommandBox(command: customSourcesStore.displayPath(for: record))
                }

                CustomSourceChecklist(result: result, now: checkedAt)
                    .padding(10)
                    .background(listBackground)

                if let document, document.hasNumbers {
                    CustomSourcePreview(
                        name: shownName,
                        glyph: previewGlyph,
                        document: document,
                        now: checkedAt
                    )
                    .transition(.opacity)
                }

                HStack(spacing: DS.Spacing.md) {
                    diyButton("customSource.sheet.file.checkAgain", symbol: "arrow.clockwise", action: reload)
                    if case .invalid(let issues) = result, issues == [.missing] {
                        diyButton("customSource.sheet.diy.sample", symbol: "wand.and.stars", action: createSample)
                    }
                    Spacer(minLength: 0)
                    Text(String(format: String(localized: "customSource.sheet.file.checked"),
                                checkedAt.formatted(date: .omitted, time: .standard)))
                        .font(.system(size: 10))
                        .foregroundStyle(DS.Palette.textTertiary)
                }
            }
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.bottom, DS.Spacing.md)
            .animation(DS.Motion.easeOut, value: result)

            footer {
                EmptyView()
            } trailing: {
                quietButton("customSource.sheet.back") { step = .prompt }
                SheetPrimaryButton(
                    title: String(localized: "customSource.sheet.file.add"),
                    isBusy: false,
                    isEnabled: canAdd,
                    action: add
                )
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: - Actions

    private func resume() {
        customSourcesStore.start()
        guard let resuming, let record = customSourcesStore.record(for: resuming) else { return }
        recordID = record.id
        name = record.name
        icon = record.icon
        kind = record.kind
        note = record.note
        reload()
        step = .file
    }

    private func cancelFromName() {
        isPresented = false
    }

    private func goToPrompt() {
        guard canContinueFromName else { return }
        if let recordID {
            customSourcesStore.updatePending(recordID, name: name, icon: icon, kind: kind, note: note)
        } else {
            recordID = customSourcesStore.beginPending(name: name, icon: icon, kind: kind, note: note).id
        }
        // A picture picked before the source had an id is imported now.
        if let pickedImage, let recordID,
           let file = customSourcesStore.importIcon(from: pickedImage, for: recordID) {
            icon = .image(file: file)
            self.pickedImage = nil
            customSourcesStore.updatePending(recordID, name: name, icon: icon, kind: kind, note: note)
        }
        copied = false
        sampleRefused = false
        step = .prompt
    }

    private func copyPrompt() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        copied = true
    }

    private func createSample() {
        guard let record else { return }
        if customSourcesStore.writeSample(for: record) {
            sampleRefused = false
            reload()
            step = .file
        } else {
            sampleRefused = true
        }
    }

    private func openFolder() {
        customSourcesStore.paths.ensureSourcesFolder()
        NSWorkspace.shared.open(customSourcesStore.paths.sources)
    }

    private func reload() {
        guard let record else { return }
        result = customSourcesStore.read(record)
        checkedAt = Date()
    }

    private func add() {
        guard let recordID, let document, document.hasNumbers else { return }
        guard customSourcesStore.activate(recordID, document: document) != nil else { return }
        settingsStore.setProviderEnabled(recordID, true)
        // The source lands in the All layout: a bar left in another mode
        // would not show it.
        if settingsStore.activeProviderMode != .all {
            settingsStore.selectScope(.all)
        }
        isPresented = false
    }
}

// MARK: - Kind row

private struct KindRow: View {
    let kind: CustomSourceKind
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: DS.Spacing.xs) {
            Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                .font(.system(size: 12))
                .foregroundStyle(isSelected ? DS.Palette.accentSettings : DS.Palette.textTertiary)
            Image(systemName: kind.symbol)
                .font(.system(size: 11))
                .foregroundStyle(DS.Palette.textSecondary)
                .frame(width: 16)
            Text(LocalizedStringKey("customSource.kind." + kind.rawValue))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DS.Palette.textPrimary)
            Text(LocalizedStringKey("customSource.kind." + kind.rawValue + ".hint"))
                .font(.system(size: 11))
                .foregroundStyle(DS.Palette.textTertiary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                .fill(isSelected ? DS.Palette.accentSettings.opacity(0.08)
                      : (hovering ? Color.white.opacity(0.04) : Color.clear))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Mark picker

/// The letter, a few symbols, or a picture of the user's.
struct CustomSourceMarkPicker: View {
    let name: String
    @Binding var icon: CustomSourceIcon
    /// A picture chosen before the source has an id to file it under.
    @Binding var pickedImage: URL?

    var body: some View {
        HStack(spacing: 6) {
            chip(isSelected: icon == .initial && pickedImage == nil, help: String(localized: "customSource.mark.letter")) {
                icon = .initial
                pickedImage = nil
            } content: {
                Text(ProviderDescriptor.initial(of: name))
                    .font(.system(size: 13, weight: .bold, design: .rounded))
            }
            ForEach(CustomSourceIcon.offeredSymbols, id: \.self) { symbol in
                chip(isSelected: icon == .symbol(symbol), help: symbol) {
                    icon = .symbol(symbol)
                    pickedImage = nil
                } content: {
                    Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                }
            }
            chip(isSelected: isImage, help: String(localized: "customSource.mark.picture")) {
                choosePicture()
            } content: {
                if let image = currentImage {
                    Image(nsImage: image)
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .frame(width: 14, height: 14)
                } else {
                    Image(systemName: "photo.badge.plus").font(.system(size: 12, weight: .semibold))
                }
            }
        }
    }

    private var isImage: Bool {
        if pickedImage != nil { return true }
        if case .image = icon { return true }
        return false
    }

    private var currentImage: NSImage? {
        if let pickedImage { return NSImage(contentsOf: pickedImage) }
        guard case .image(let file) = icon else { return nil }
        return ProviderGlyphImages.image(for: .image(file: file))
    }

    private func chip<Content: View>(
        isSelected: Bool,
        help: String,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Button(action: action) {
            content()
                .foregroundStyle(isSelected ? DS.Palette.accentSettings : DS.Palette.textSecondary)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                        .fill(isSelected ? DS.Palette.accentSettings.opacity(0.12) : Color.white.opacity(0.05))
                        .overlay(
                            RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                                .stroke(isSelected ? DS.Palette.accentSettings.opacity(0.5) : Color.white.opacity(0.06), lineWidth: 1)
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func choosePicture() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic, .svg, .icns]
        panel.prompt = String(localized: "customSource.mark.picture.prompt")
        panel.message = String(localized: "customSource.mark.picture.message")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url, NSImage(contentsOf: url) != nil else { return }
        pickedImage = url
        icon = .initial
    }
}

// MARK: - Checklist

/// The four checks of the file step, each ticking on its own, and what is
/// wrong in plain words with the field it is about.
struct CustomSourceChecklist: View {
    let result: CustomSourceReadResult
    let now: Date

    private enum CheckState {
        case done
        case waiting
        case failed
        case warning
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row(found, title: "customSource.check.found", detail: foundDetail)
            row(json, title: "customSource.check.json", detail: jsonDetail)
            row(numbers, title: "customSource.check.numbers", detail: numbersDetail)
            row(fresh, title: "customSource.check.fresh", detail: freshDetail)
            if let error = result.document?.error {
                row(.warning, title: "customSource.check.scriptError", detail: error)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var issues: [CustomSourceIssue] { result.issues }

    private var isMissing: Bool { issues == [.missing] }

    private var isJSONIssue: Bool {
        issues.contains { issue in
            switch issue {
            case .notJSON, .empty, .unreadable, .notAnObject: return true
            default: return false
            }
        }
    }

    private var found: CheckState { isMissing ? .waiting : .done }

    private var json: CheckState {
        if isMissing { return .waiting }
        return isJSONIssue ? .failed : .done
    }

    private var numbers: CheckState {
        if isMissing || isJSONIssue { return .waiting }
        if let document = result.document {
            return document.hasNumbers ? .done : .warning
        }
        return .failed
    }

    private var fresh: CheckState {
        guard let document = result.document else { return .waiting }
        return document.isStale(now: now) ? .warning : .done
    }

    private var foundDetail: String? {
        isMissing ? String(localized: "customSource.check.found.waiting") : nil
    }

    private var jsonDetail: String? {
        isJSONIssue ? issues.first?.message : nil
    }

    private var numbersDetail: String? {
        if let document = result.document {
            return document.hasNumbers
                ? LocalFileUsageSource.summary(of: document)
                : String(localized: "customSource.check.numbers.errorOnly")
        }
        guard !isMissing, !isJSONIssue else { return nil }
        return issues.map(\.message).joined(separator: "\n")
    }

    private var freshDetail: String? {
        guard let document = result.document else { return nil }
        let when = document.updatedAt.formatted(.relative(presentation: .named, unitsStyle: .wide))
        return document.isStale(now: now)
            ? String(format: String(localized: "customSource.check.fresh.late"), when)
            : String(format: String(localized: "customSource.check.fresh.ok"), when)
    }

    private func row(_ state: CheckState, title: LocalizedStringKey, detail: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            icon(state)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(state == .waiting ? DS.Palette.textTertiary : DS.Palette.textPrimary)
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(state == .failed || state == .warning ? DS.Palette.semanticWarning : DS.Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
        .animation(DS.Motion.easeOut, value: state)
    }

    @ViewBuilder
    private func icon(_ state: CheckState) -> some View {
        switch state {
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(DS.Palette.semanticSuccess)
        case .waiting:
            Image(systemName: "circle.dotted")
                .font(.system(size: 12))
                .foregroundStyle(DS.Palette.textTertiary)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(DS.Palette.semanticWarning)
        case .warning:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(DS.Palette.semanticWarning)
        }
    }
}

// MARK: - Preview

/// How the source will look: its mark and name, then a ring per window
/// (four at most) and its balance, from the file as it is now.
struct CustomSourcePreview: View {
    let name: String
    let glyph: ProviderGlyphShape
    let document: CustomSourceDocument
    let now: Date

    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var settingsStore: SettingsStore

    var body: some View {
        let snapshots = ProviderWindowResolver.windows(
            CustomSourceDecoder.payload(from: document).windows,
            margin: Double(settingsStore.pacingMargin),
            schedule: settingsStore.pacingSchedule,
            now: now,
            keepOrder: true,
            wordedPools: true
        )
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(spacing: 6) {
                ProviderGlyphMark(glyph: glyph, size: 13)
                    .foregroundStyle(DS.Palette.textPrimary)
                Text(name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DS.Palette.textPrimary)
                if let plan = ProviderConnectionSummary.planLabel(document.plan) {
                    FlowChips(items: [plan])
                }
                Spacer(minLength: 0)
                Text("customSource.preview.label")
                    .font(DS.Typography.micro)
                    .tracking(1.2)
                    .textCase(.uppercase)
                    .foregroundStyle(DS.Palette.textTertiary)
            }
            HStack(alignment: .top, spacing: DS.Spacing.md) {
                ForEach(snapshots.prefix(4)) { window in
                    ring(window)
                }
                if let balance = document.balance {
                    VStack(spacing: 4) {
                        Text(balance.formattedValue)
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(DS.Palette.textPrimary)
                            .frame(height: 44)
                        Text(balance.label ?? String(localized: "customSource.preview.balance"))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(DS.Palette.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(DS.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .fill(Color.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                        .stroke(DS.Palette.glassBorder, lineWidth: 1)
                )
        )
    }

    private func ring(_ window: ProviderWindowSnapshot) -> some View {
        // The dashboard's rule, so the preview is what the user will get:
        // Smart Color when it is on and the window has a length, the
        // theme's thresholds otherwise.
        let color = GaugeColorResolver.color(
            mode: GaugeColorResolver.mode(
                smartColorEnabled: settingsStore.smartColorEnabled,
                windowDuration: window.windowDuration
            ),
            utilization: window.pct,
            resetDate: window.resetDate,
            windowDuration: window.windowDuration,
            theme: themeStore.current,
            thresholds: themeStore.thresholds,
            pacingMargin: Double(settingsStore.pacingMargin),
            now: now,
            profile: settingsStore.smartColorProfile
        )
        return VStack(spacing: 4) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.08), lineWidth: 4)
                Circle()
                    .trim(from: 0, to: CGFloat(min(max(window.pct, 0), 100)) / 100)
                    .stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(window.pct)%")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(DS.Palette.textPrimary)
            }
            .frame(width: 44, height: 44)
            Text(window.title ?? window.label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(DS.Palette.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: 76)
            if window.resetDate != nil {
                Text(window.relativeReset)
                    .font(.system(size: 9))
                    .foregroundStyle(DS.Palette.textTertiary)
                    .lineLimit(1)
                    .frame(maxWidth: 76)
            }
        }
    }
}

// MARK: - Rename

/// Renames an added source or gives it another mark. Its file, layouts and
/// alerts stay as they are.
struct CustomSourceDetailsSheet: View {
    let record: CustomSourceRecord
    @Binding var isPresented: Bool

    @EnvironmentObject private var customSourcesStore: CustomSourcesStore

    @State private var name = ""
    @State private var icon: CustomSourceIcon = .initial
    @State private var pickedImage: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            Text("customSource.details.title")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DS.Palette.textPrimary)
            VStack(alignment: .leading, spacing: 6) {
                Text("customSource.sheet.name.label")
                    .font(DS.Typography.micro).tracking(1.2).textCase(.uppercase)
                    .foregroundStyle(DS.Palette.textTertiary)
                TextField(String(localized: "customSource.sheet.name.placeholder"), text: $name)
                    .textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("customSource.sheet.mark.label")
                    .font(DS.Typography.micro).tracking(1.2).textCase(.uppercase)
                    .foregroundStyle(DS.Palette.textTertiary)
                CustomSourceMarkPicker(name: name, icon: $icon, pickedImage: $pickedImage)
            }
            Text("customSource.details.hint")
                .font(.system(size: 10))
                .foregroundStyle(DS.Palette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(String(localized: "customSource.sheet.cancel")) { isPresented = false }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DS.Palette.textSecondary)
                    .keyboardShortcut(.cancelAction)
                    .padding(.horizontal, DS.Spacing.sm)
                SheetPrimaryButton(
                    title: String(localized: "customSource.details.save"),
                    isBusy: false,
                    isEnabled: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    action: save
                )
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DS.Spacing.lg)
        .frame(width: 460)
        .background(.ultraThinMaterial)
        .background(Color.black.opacity(0.55))
        .onAppear {
            name = record.name
            icon = record.icon
        }
    }

    private func save() {
        var chosen = icon
        if let pickedImage, let file = customSourcesStore.importIcon(from: pickedImage, for: record.id) {
            chosen = .image(file: file)
        }
        customSourcesStore.update(record.id, name: name, icon: chosen)
        isPresented = false
    }
}
