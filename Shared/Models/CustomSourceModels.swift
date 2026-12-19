import Foundation

// MARK: - The user's record

/// A source the user added through "Add your own source": a tool TokenEater
/// has no built-in source for, whose numbers a script of the user's writes
/// to `~/.tokeneater/sources/<slug>.json`.
///
/// Stored in `UserDefaults` under `customSources.v1`, which the sandboxed
/// widget cannot read: what the widget needs of it goes into
/// `providers-index.json` (`ProviderIndexEntry`). The record holds no
/// secret and nothing read from the file but the window ids the first
/// layouts were built from.
struct CustomSourceRecord: Codable, Equatable, Identifiable, Sendable {
    /// `custom-<uuid>`, stable for the life of the source: every key,
    /// layout element and alert of the source is built from it.
    let id: ProviderID
    /// The file's name without `.json`. Lowercase ASCII letters, digits and
    /// `-` (`CustomSourceSlug`), so it is also safe in a launchd label.
    let slug: String
    var name: String
    var icon: CustomSourceIcon
    /// What the user said the tool is, which tunes the prompt.
    var kind: CustomSourceKind
    /// The user's own words for the agent, if any.
    var note: String
    /// Pending while the guided screen waits for the file: the source is not
    /// registered yet and only shows in Settings ("waiting for its file").
    var isPending: Bool
    /// The windows the first layouts show, read from the file when the user
    /// added it. Only used to seed; never updated after.
    var seedWindowIDs: [String]
    let createdAt: Date

    init(
        id: ProviderID,
        slug: String,
        name: String,
        icon: CustomSourceIcon = .initial,
        kind: CustomSourceKind = .cli,
        note: String = "",
        isPending: Bool = true,
        seedWindowIDs: [String] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.slug = slug
        self.name = name
        self.icon = icon
        self.kind = kind
        self.note = note
        self.isPending = isPending
        self.seedWindowIDs = seedWindowIDs
        self.createdAt = createdAt
    }

    /// A fresh `custom-<uuid>` id. Always valid: lowercase hex and dashes.
    static func newID() -> ProviderID {
        ProviderID(rawValue: "custom-" + UUID().uuidString.lowercased())!
    }

    static func isCustom(_ id: ProviderID) -> Bool {
        id.rawValue.hasPrefix("custom-")
    }

    /// The name shown everywhere, never empty.
    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? slug : trimmed
    }

    /// The launchd label the prompt asks the agent to use.
    var launchdLabel: String { "dev.tokeneater.source.\(slug)" }
}

/// The mark of a custom source. The user picks it in the guided screen; the
/// file's own `icon` field is only read while the user kept the letter.
enum CustomSourceIcon: Codable, Equatable, Hashable, Sendable {
    /// The first letter of the name in a ring.
    case initial
    /// An SF Symbol, by name.
    case symbol(String)
    /// A picture, re-encoded by the app into the shared folder as a small PNG
    /// (`file` is that copy's name, never a path), so the sandboxed widget
    /// can draw it too.
    case image(file: String)

    /// Stored as one string: `initial`, `sf:<name>`, `png:<file>`.
    var rawValue: String {
        switch self {
        case .initial: return "initial"
        case .symbol(let name): return "sf:" + name
        case .image(let file): return "png:" + file
        }
    }

    init(rawValue: String) {
        if rawValue.hasPrefix("sf:"), rawValue.count > 3 {
            self = .symbol(String(rawValue.dropFirst(3)))
        } else if rawValue.hasPrefix("png:"), let file = CustomSourceIcon.safeFileName(String(rawValue.dropFirst(4))) {
            self = .image(file: file)
        } else {
            self = .initial
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// A file name with no folder in it, so an icon can never point outside
    /// the shared folder.
    static func safeFileName(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.count <= 128, !raw.hasPrefix("."),
              raw.unicodeScalars.allSatisfy({ scalar in
                  ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
                      || ("0"..."9").contains(scalar) || "-_.".unicodeScalars.contains(scalar)
              })
        else { return nil }
        return raw
    }

    /// The symbols the guided screen offers, after the letter.
    static let offeredSymbols = [
        "bolt.fill", "sparkles", "flame.fill", "cpu", "terminal.fill",
        "cloud.fill", "cube.fill", "globe", "chart.bar.fill", "wand.and.stars",
    ]
}

/// What the tool is, in the user's terms. Picks the paragraph of the prompt
/// that tells the agent where to look first.
enum CustomSourceKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case cli
    case website
    case api
    case other

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .cli: return "terminal"
        case .website: return "safari"
        case .api: return "key"
        case .other: return "questionmark.circle"
        }
    }
}

// MARK: - Words

/// A catalog entry with its English text as the fallback, for the sentences
/// a custom source's problems are told in: they travel through the store and
/// the cache as plain strings, so they must read right even where no catalog
/// is loaded (the unit tests).
enum CustomSourceText {
    static func localized(_ key: String, _ english: String) -> String {
        Bundle.main.localizedString(forKey: key, value: english, table: nil)
    }
}

// MARK: - Slugs

/// File names of custom sources: what the user typed, made safe.
enum CustomSourceSlug {
    static let maxLength = 40

    /// "Meta Muse" -> `meta-muse`, "Cursor (team)" -> `cursor-team`,
    /// "Évolution" -> `evolution`. Empty when nothing usable is left.
    static func make(from name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        var out = ""
        var lastWasDash = false
        for scalar in folded.unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                out.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !out.isEmpty, !lastWasDash {
                out.append("-")
                lastWasDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        if out.count > maxLength {
            out = String(out.prefix(maxLength))
            while out.hasSuffix("-") { out.removeLast() }
        }
        return out
    }

    /// `make(from:)`, then `-2`, `-3`... until it is not in `taken`. Falls
    /// back on `source` for a name with no usable letter.
    static func unique(from name: String, taken: Set<String>) -> String {
        let base = make(from: name).isEmpty ? "source" : make(from: name)
        guard taken.contains(base) else { return base }
        var index = 2
        while taken.contains("\(base)-\(index)") { index += 1 }
        return "\(base)-\(index)"
    }

    static func isValid(_ slug: String) -> Bool {
        !slug.isEmpty && slug.count <= maxLength && slug == make(from: slug)
    }
}

// MARK: - Paths

/// Where custom sources live on disk. Plain and easy for a script to reach:
/// `~/.tokeneater/sources/`, one `<slug>.json` per source. The real home
/// directory, never a sandbox container (see AGENTS.md).
struct CustomSourcePaths: Sendable, Equatable {
    let home: URL

    init(home: URL? = nil) {
        self.home = home ?? URL(fileURLWithPath: ClaudeConfigDirResolver.realHome(), isDirectory: true)
    }

    var root: URL { home.appendingPathComponent(".tokeneater", isDirectory: true) }
    var sources: URL { root.appendingPathComponent("sources", isDirectory: true) }
    var scripts: URL { root.appendingPathComponent("scripts", isDirectory: true) }
    var logs: URL { root.appendingPathComponent("logs", isDirectory: true) }

    func file(for slug: String) -> URL {
        sources.appendingPathComponent(slug + ".json")
    }

    /// `~/...` for display.
    func display(_ url: URL) -> String {
        let path = url.path
        let homePath = home.path
        guard path.hasPrefix(homePath + "/") else { return path }
        return "~" + path.dropFirst(homePath.count)
    }

    /// Creates `~/.tokeneater/sources/` when missing.
    @discardableResult
    func ensureSourcesFolder() -> Bool {
        do {
            try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
            return true
        } catch {
            return false
        }
    }
}

// MARK: - The file, decoded

/// One custom source file, read and checked (`CustomSourceDecoder`).
struct CustomSourceDocument: Equatable, Sendable {
    var name: String?
    var icon: String?
    var plan: String?
    var updatedAt: Date
    /// How often the user's job runs, when the file says.
    var refreshSeconds: TimeInterval?
    var windows: [CustomSourceWindow]
    var balance: CustomSourceBalance?
    /// The script's own words when it could not measure.
    var error: String?

    /// Numbers older than this read as late: twice the job's interval (ten
    /// minutes at least), or an hour when the file does not say.
    var staleAfter: TimeInterval {
        guard let refreshSeconds, refreshSeconds > 0 else { return 3600 }
        return max(600, refreshSeconds * 2)
    }

    func isStale(now: Date = Date()) -> Bool {
        now.timeIntervalSince(updatedAt) > staleAfter
    }

    /// Something to draw: a window or a balance.
    var hasNumbers: Bool { !windows.isEmpty || balance != nil }
}

struct CustomSourceWindow: Equatable, Sendable {
    /// The id as the file wrote it (made unique within the file).
    let id: String
    let label: String?
    /// Used, 0 to 100.
    let percent: Double
    let resetsAt: Date?
    let windowSeconds: TimeInterval?
}

struct CustomSourceBalance: Equatable, Sendable {
    let label: String?
    let value: Double
    let unit: String?

    /// "$12.50", "12.5 €", "1,200 credits".
    var formattedValue: String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = value.rounded() == value ? 0 : 2
        formatter.minimumFractionDigits = value.rounded() == value ? 0 : 2
        let number = formatter.string(from: NSNumber(value: value)) ?? String(value)
        guard let unit = unit?.trimmingCharacters(in: .whitespaces), !unit.isEmpty else { return number }
        if ["$", "£", "¥"].contains(unit) { return unit + number }
        return number + " " + unit
    }
}

/// What can be wrong with a file, each with the field it is about, so the
/// screen can say exactly what to fix.
enum CustomSourceIssue: Equatable, Sendable {
    case missing
    case unreadable
    case empty
    case notJSON(line: Int?)
    case notAnObject
    case newerVersion(Int)
    case missingField(String)
    case notANumber(field: String)
    case notText(field: String)
    case notAList(field: String)
    case notAnObjectField(field: String)
    case badDate(field: String, value: String)
    case dateWithoutTimeZone(field: String, value: String)
    case percentOutOfRange(field: String, value: Double)
    case negative(field: String, value: Double)
    case notPositive(field: String, value: Double)
    case needsPercent(field: String)
    case nothingToShow

    /// The field the issue is about, as a JSON path (`windows[0].percent`).
    var field: String? {
        switch self {
        case .missingField(let f), .notANumber(let f), .notText(let f), .notAList(let f),
             .notAnObjectField(let f), .needsPercent(let f):
            return f
        case .badDate(let f, _), .dateWithoutTimeZone(let f, _), .percentOutOfRange(let f, _),
             .negative(let f, _), .notPositive(let f, _):
            return f
        case .missing, .unreadable, .empty, .notJSON, .notAnObject, .newerVersion, .nothingToShow:
            return nil
        }
    }

    /// One plain sentence: what is wrong and how to fix it.
    var message: String {
        let format = Bundle.main.localizedString(forKey: localizationKey, value: nil, table: nil)
        return String(format: format, arguments: arguments)
    }

    /// The catalog entry of `message`.
    var localizationKey: String {
        switch self {
        case .missing: return "customSource.issue.missing"
        case .unreadable: return "customSource.issue.unreadable"
        case .empty: return "customSource.issue.empty"
        case .notJSON(let line): return line == nil ? "customSource.issue.notJSON" : "customSource.issue.notJSON.line"
        case .notAnObject: return "customSource.issue.notAnObject"
        case .newerVersion: return "customSource.issue.newerVersion"
        case .missingField: return "customSource.issue.missingField"
        case .notANumber: return "customSource.issue.notANumber"
        case .notText: return "customSource.issue.notText"
        case .notAList: return "customSource.issue.notAList"
        case .notAnObjectField: return "customSource.issue.notAnObjectField"
        case .badDate: return "customSource.issue.badDate"
        case .dateWithoutTimeZone: return "customSource.issue.noTimeZone"
        case .percentOutOfRange: return "customSource.issue.percentRange"
        case .negative: return "customSource.issue.negative"
        case .notPositive: return "customSource.issue.notPositive"
        case .needsPercent: return "customSource.issue.needsPercent"
        case .nothingToShow: return "customSource.issue.nothingToShow"
        }
    }

    /// What fills the entry's placeholders, in order.
    var arguments: [CVarArg] {
        switch self {
        case .missing, .unreadable, .empty, .notAnObject, .nothingToShow: return []
        case .notJSON(let line): return line.map { [$0] } ?? []
        case .newerVersion(let version): return [version]
        case .missingField(let f), .notANumber(let f), .notText(let f), .notAList(let f),
             .notAnObjectField(let f), .needsPercent(let f):
            return [f]
        case .badDate(let f, let value), .dateWithoutTimeZone(let f, let value): return [f, value]
        case .percentOutOfRange(let f, let value), .negative(let f, let value), .notPositive(let f, let value):
            return [f, Self.number(value)]
        }
    }

    private static func number(_ value: Double) -> String {
        value.rounded() == value && abs(value) < 1e15 ? String(Int(value)) : String(value)
    }
}

/// A file as the guided screen and the source see it: decoded, or why not.
enum CustomSourceReadResult: Equatable, Sendable {
    case valid(CustomSourceDocument)
    case invalid([CustomSourceIssue])

    var document: CustomSourceDocument? {
        if case .valid(let document) = self { return document }
        return nil
    }

    var issues: [CustomSourceIssue] {
        if case .invalid(let issues) = self { return issues }
        return []
    }
}

extension CustomSourceIssue: Error {}
