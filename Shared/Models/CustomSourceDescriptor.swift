import Foundation

extension ProviderDescriptor {
    /// The descriptor of a custom source: the user's name and mark, the
    /// surfaces, alerts and widget every provider gets, and nothing the file
    /// cannot carry (History, per-model pools, Extra Credits, Agent
    /// Watchers, outages). Its storage names derive from its id.
    ///
    /// - Parameter fileIcon: the file's own `icon`, used while the user kept
    ///   the letter.
    static func customSource(_ record: CustomSourceRecord, fileIcon: String? = nil) -> ProviderDescriptor {
        ProviderDescriptor(
            id: record.id,
            // No catalog has it, so the user's name shows (`fallbackName`).
            displayNameKey: "provider.\(record.id.rawValue).name",
            fallbackName: record.displayName,
            glyph: customGlyph(record, fileIcon: fileIcon),
            capabilities: [
                .usageWindows: .full,
                .smartColor: .full,
                .pacing: .partial(reasonKey: "capability.pacing.custom"),
                .notifications: .full,
                .surfaces: .full,
                .widgets: .full,
                .history: .none,
                .perModel: .none,
                .extraCredits: .none,
                .agentWatchers: .none,
                .outageDetection: .none,
            ],
            windowPolicy: .classifiedAsListed,
            setup: ProviderSetup(loginCommand: "", helpURL: CustomSourceLinks.guide),
            storage: .namespaced(record.id),
            seeds: ProviderSeeds(windows: record.seedWindowIDs.prefix(2).compactMap { id in
                WindowRef.window(CustomSourceDecoder.windowID(for: id))
            })
        )
    }

    var isCustomSource: Bool { CustomSourceRecord.isCustom(id) }

    private static func customGlyph(_ record: CustomSourceRecord, fileIcon: String?) -> ProviderGlyphShape {
        switch record.icon {
        case .symbol(let name): return .symbol(name)
        case .image(let file): return .image(file: file)
        case .initial:
            if let fileIcon, fileIcon.hasPrefix("sf:"), fileIcon.count > 3 {
                return .symbol(String(fileIcon.dropFirst(3)))
            }
            return .initial(initial(of: record.displayName))
        }
    }

    /// The first letter or digit of a name, upper case.
    static func initial(of name: String) -> String {
        guard let first = name.first(where: { $0.isLetter || $0.isNumber }) else { return "?" }
        return String(first).uppercased()
    }
}

/// Where the format is documented, for the screens that link to it.
enum CustomSourceLinks {
    static let guide = URL(string: "https://github.com/AThevon/TokenEater/blob/main/docs/custom-sources.md")
}
