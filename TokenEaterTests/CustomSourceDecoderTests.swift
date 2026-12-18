import Foundation
import Testing

@Suite("Custom source file decoding")
struct CustomSourceDecoderTests {

    private func decode(_ json: String) -> CustomSourceReadResult {
        CustomSourceDecoder.decode(Data(json.utf8))
    }

    private func document(_ json: String) throws -> CustomSourceDocument {
        try #require(decode(json).document, "expected a valid file, got \(decode(json).issues)")
    }

    private func issues(_ json: String) -> [CustomSourceIssue] {
        decode(json).issues
    }

    // MARK: - Valid files

    @Test("every field of a full file is read")
    func fullFile() throws {
        let doc = try document("""
        {
          "version": 1,
          "name": "Amp",
          "icon": "sf:bolt.fill",
          "plan": "Pro",
          "updatedAt": "2026-12-17T10:00:00Z",
          "refreshSeconds": 300,
          "windows": [
            { "id": "monthly", "label": "Orb credits", "percent": 85, "resetsAt": "2027-01-01T00:00:00Z", "windowSeconds": 2592000 },
            { "id": "gpt-x", "label": "GPT-X", "used": 40, "limit": 200, "resetsAt": "2026-12-20T00:00:00.500Z", "windowSeconds": 604800 }
          ],
          "balance": { "label": "Credits left", "value": 12.5, "unit": "$" }
        }
        """)
        #expect(doc.name == "Amp")
        #expect(doc.icon == "sf:bolt.fill")
        #expect(doc.plan == "Pro")
        #expect(doc.updatedAt == Date(timeIntervalSince1970: 1_797_501_600))
        #expect(doc.refreshSeconds == 300)
        #expect(doc.staleAfter == 600)
        #expect(doc.windows.count == 2)
        #expect(doc.windows[0] == CustomSourceWindow(
            id: "monthly", label: "Orb credits", percent: 85,
            resetsAt: Date(timeIntervalSince1970: 1_798_761_600), windowSeconds: 2_592_000
        ))
        #expect(doc.windows[1].percent == 20)
        #expect(doc.windows[1].resetsAt != nil)
        #expect(doc.balance == CustomSourceBalance(label: "Credits left", value: 12.5, unit: "$"))
        #expect(doc.balance?.formattedValue.hasPrefix("$") == true)
        #expect(doc.error == nil)
        #expect(doc.hasNumbers)
    }

    @Test("defaults: no version reads as 1, no id comes from the label, no label stays nil")
    func defaults() throws {
        let doc = try document("""
        { "updatedAt": 1797501600, "windows": [ { "label": "Fast Requests", "percent": 10 }, { "percent": 20 } ] }
        """)
        #expect(doc.windows.map(\.id) == ["fast-requests", "window-2"])
        #expect(doc.windows[1].label == nil)
        #expect(doc.windows[0].resetsAt == nil)
        #expect(doc.windows[0].windowSeconds == nil)
        #expect(doc.staleAfter == 3600, "an hour when the file does not say how often it runs")
    }

    @Test("unknown fields and nulls are ignored")
    func unknownFieldsAndNulls() throws {
        let doc = try document("""
        { "version": 1, "updatedAt": "2026-12-17T10:00:00Z", "debug": { "raw": [1, 2] }, "plan": null,
          "windows": [ { "id": "a", "percent": 5, "resetsAt": null, "windowSeconds": null, "note": "x" } ], "error": null }
        """)
        #expect(doc.plan == nil)
        #expect(doc.error == nil)
        #expect(doc.windows.first?.resetsAt == nil)
    }

    @Test("numbers written as strings, dates as Unix seconds or milliseconds, offsets and spaces")
    func lenientValues() throws {
        let doc = try document("""
        { "updatedAt": "1797501600", "windows": [
          { "id": "a", "percent": "85", "resetsAt": 1797501600000 },
          { "id": "b", "percent": "40%", "resetsAt": "2026-12-17T11:00:00+01:00" },
          { "id": "c", "used": "3", "limit": "4", "resetsAt": "2026-12-17 10:00:00Z" }
        ] }
        """)
        let target = Date(timeIntervalSince1970: 1_797_501_600)
        #expect(doc.updatedAt == target)
        #expect(doc.windows.map(\.percent) == [85, 40, 75])
        #expect(doc.windows.map(\.resetsAt) == [target, target, target])
    }

    @Test("used over limit reads as full, never past it")
    func overage() throws {
        let doc = try document(#"{ "updatedAt": 1797501600, "windows": [ { "id": "a", "used": 520, "limit": 500 } ] }"#)
        #expect(doc.windows.first?.percent == 100)
    }

    @Test("a balance alone is enough: a tool with no limit")
    func balanceOnly() throws {
        let doc = try document(#"{ "updatedAt": 1797501600, "balance": { "value": 3 } }"#)
        #expect(doc.windows.isEmpty)
        #expect(doc.balance?.value == 3)
        #expect(doc.hasNumbers)
        let payload = CustomSourceDecoder.payload(from: doc)
        #expect(payload.windows.isEmpty)
        #expect(payload.footerFacts.map(\.id) == ["balance"])
    }

    @Test("an error alone is valid: the script says why it could not measure")
    func errorOnly() throws {
        let doc = try document(#"{ "updatedAt": 1797501600, "error": "  Not logged in: run amp login  " }"#)
        #expect(doc.error == "Not logged in: run amp login")
        #expect(!doc.hasNumbers)
    }

    @Test("two windows with one id get told apart")
    func duplicateIDs() throws {
        let doc = try document(#"{ "updatedAt": 1797501600, "windows": [ { "id": "a", "percent": 1 }, { "id": "a", "percent": 2 }, { "id": "a b", "percent": 3 } ] }"#)
        #expect(doc.windows.map(\.id) == ["a", "a-2", "a-b"])
    }

    // MARK: - Problems

    @Test("not JSON at all, with the line when the parser gives one")
    func notJSON() {
        let found = issues("{\n  \"updatedAt\": 1797501600\n  \"windows\": [\n    { \"percent\": 5 }\n  ]\n}")
        guard case .notJSON = found.first else {
            Issue.record("expected notJSON, got \(found)")
            return
        }
        #expect(issues("") == [.empty])
        #expect(issues("   \n") == [.empty])
        #expect(issues("[1, 2]") == [.notAnObject])
    }

    @Test("updatedAt is required, and a bad or zone-less date says so")
    func dates() {
        #expect(issues(#"{ "windows": [ { "percent": 5 } ] }"#) == [.missingField("updatedAt")])
        #expect(issues(#"{ "updatedAt": "yesterday", "windows": [ { "percent": 5 } ] }"#)
                == [.badDate(field: "updatedAt", value: "yesterday")])
        #expect(issues(#"{ "updatedAt": "2026-12-17T10:00:00", "windows": [ { "percent": 5 } ] }"#)
                == [.dateWithoutTimeZone(field: "updatedAt", value: "2026-12-17T10:00:00")])
        #expect(issues(#"{ "updatedAt": 1797501600, "windows": [ { "percent": 5, "resetsAt": "soon" } ] }"#)
                == [.badDate(field: "windows[0].resetsAt", value: "soon")])
    }

    @Test("percent out of range names the field and the value")
    func percentRange() {
        let found = issues(#"{ "updatedAt": 1797501600, "windows": [ { "id": "ok", "percent": 5 }, { "percent": 120 } ] }"#)
        #expect(found == [.percentOutOfRange(field: "windows[1].percent", value: 120)])
        #expect(found.first?.field == "windows[1].percent")
        #expect(issues(#"{ "updatedAt": 1797501600, "windows": [ { "percent": -1 } ] }"#)
                == [.percentOutOfRange(field: "windows[0].percent", value: -1)])
    }

    @Test("a window needs a percentage, or both used and limit, as numbers")
    func windowNumbers() {
        #expect(issues(#"{ "updatedAt": 1797501600, "windows": [ { "id": "a" } ] }"#) == [.needsPercent(field: "windows[0]")])
        #expect(issues(#"{ "updatedAt": 1797501600, "windows": [ { "used": 3 } ] }"#) == [.missingField("windows[0].limit")])
        #expect(issues(#"{ "updatedAt": 1797501600, "windows": [ { "limit": 3 } ] }"#) == [.missingField("windows[0].used")])
        #expect(issues(#"{ "updatedAt": 1797501600, "windows": [ { "used": 3, "limit": 0 } ] }"#)
                == [.notPositive(field: "windows[0].limit", value: 0)])
        #expect(issues(#"{ "updatedAt": 1797501600, "windows": [ { "used": -3, "limit": 4 } ] }"#)
                == [.negative(field: "windows[0].used", value: -3)])
        #expect(issues(#"{ "updatedAt": 1797501600, "windows": [ { "percent": true } ] }"#)
                == [.notANumber(field: "windows[0].percent")])
        #expect(issues(#"{ "updatedAt": 1797501600, "windows": [ { "percent": 1, "windowSeconds": -5 } ] }"#)
                == [.notPositive(field: "windows[0].windowSeconds", value: -5)])
    }

    @Test("shapes: windows must be a list of objects, balance an object with a value")
    func shapes() {
        #expect(issues(#"{ "updatedAt": 1797501600, "windows": { "percent": 5 } }"#) == [.notAList(field: "windows")])
        #expect(issues(#"{ "updatedAt": 1797501600, "windows": [ 5 ] }"#) == [.notAnObjectField(field: "windows[0]")])
        #expect(issues(#"{ "updatedAt": 1797501600, "balance": 5 }"#) == [.notAnObjectField(field: "balance")])
        #expect(issues(#"{ "updatedAt": 1797501600, "balance": { "label": "x" } }"#) == [.missingField("balance.value")])
    }

    @Test("a newer version, and a file with nothing to show")
    func versionAndEmpty() {
        #expect(issues(#"{ "version": 2, "updatedAt": 1797501600, "windows": [ { "percent": 5 } ] }"#) == [.newerVersion(2)])
        #expect(issues(#"{ "updatedAt": 1797501600, "windows": [] }"#) == [.nothingToShow])
    }

    @Test("every issue has a sentence in both catalogs, naming its field, with as many placeholders as values")
    func messages() throws {
        let all: [CustomSourceIssue] = [
            .missing, .unreadable, .empty, .notJSON(line: 3), .notJSON(line: nil), .notAnObject, .newerVersion(2),
            .missingField("updatedAt"), .notANumber(field: "f"), .notText(field: "f"), .notAList(field: "f"),
            .notAnObjectField(field: "f"), .badDate(field: "f", value: "v"), .dateWithoutTimeZone(field: "f", value: "v"),
            .percentOutOfRange(field: "windows[0].percent", value: 120), .negative(field: "f", value: -1),
            .notPositive(field: "f", value: 0), .needsPercent(field: "f"), .nothingToShow,
        ]
        for language in ["en", "fr"] {
            let catalog = try Self.catalog(language)
            for issue in all {
                let format = try #require(catalog[issue.localizationKey], "\(language): no \(issue.localizationKey)")
                let placeholders = Self.placeholderCount(format)
                #expect(placeholders == issue.arguments.count, "\(language) \(issue.localizationKey)")
                let sentence = String(format: format, arguments: issue.arguments)
                if let field = issue.field { #expect(sentence.contains(field)) }
                #expect(!sentence.contains("\u{2014}"), "no em dash")
            }
            let range = String(format: try #require(catalog["customSource.issue.percentRange"]),
                               arguments: CustomSourceIssue.percentOutOfRange(field: "windows[0].percent", value: 120).arguments)
            #expect(range.contains("120"))
        }
    }

    /// Distinct values a format reads: `%1$@ ... %2$@ ... %2$@` reads two.
    static func placeholderCount(_ format: String) -> Int {
        var positions = Set<Int>()
        var plain = 0
        for match in format.matches(of: #/%(?:(\d)\$)?(?:@|ld|d)/#) {
            if let position = match.1.flatMap({ Int($0) }) { positions.insert(position) } else { plain += 1 }
        }
        return max(plain, positions.max() ?? 0)
    }

    static func catalog(_ language: String) throws -> [String: String] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Shared/\(language).lproj/Localizable.strings")
        return try #require(NSDictionary(contentsOf: url) as? [String: String], "unreadable \(url.path)")
    }

    // MARK: - Into the app's model

    @Test("windows keep the file's ids unless they could pass for a cadence or a scope")
    func payloadIDs() throws {
        let doc = try document(#"""
        { "updatedAt": 1797501600, "windows": [
          { "id": "monthly", "percent": 1, "windowSeconds": 2592000 },
          { "id": "model:gpt-x", "label": "GPT-X", "percent": 2 },
          { "id": "orbs", "percent": 3 }
        ] }
        """#)
        let payload = CustomSourceDecoder.payload(from: doc)
        let ids = payload.windows.map { $0.id }
        let titles = payload.windows.map { $0.title }
        let accountWide = payload.windows.allSatisfy { $0.isAccountWide }
        #expect(ids == ["w.monthly", "w.model:gpt-x", "orbs"])
        #expect(accountWide)
        #expect(titles == [nil, "GPT-X", "orbs"])
        #expect(payload.windows[0].cadence == .monthly)
        #expect(payload.windows[2].duration == 0, "no length given, none learnt yet")
        #expect(CustomSourceDecoder.payload(from: doc, durations: ["orbs": 86_400]).windows[2].cadence == .daily)
    }

    @Test("a window's length is learnt from two resets it reported")
    func cadenceInference() {
        let first = Date(timeIntervalSince1970: 1_797_501_600)
        let window = { (reset: Date) in
            CustomSourceWindow(id: "orbs", label: nil, percent: 10, resetsAt: reset, windowSeconds: nil)
        }
        var memory = CustomSourceCadence.update(.init(), with: [window(first)])
        #expect(memory.durations.isEmpty)
        // A reset that slid by minutes is not a new period.
        memory = CustomSourceCadence.update(memory, with: [window(first.addingTimeInterval(600))])
        #expect(memory.durations.isEmpty)
        memory = CustomSourceCadence.update(memory, with: [window(first.addingTimeInterval(600 + 7 * 86_400))])
        #expect(memory.durations["orbs"] == TimeInterval(604_800))
        // A window the file dropped is forgotten.
        memory = CustomSourceCadence.update(memory, with: [])
        #expect(memory == .init())
    }

    @Test("slugs: safe, readable, unique")
    func slugs() {
        #expect(CustomSourceSlug.make(from: "Meta Muse") == "meta-muse")
        #expect(CustomSourceSlug.make(from: "  Évolution (team) ") == "evolution-team")
        #expect(CustomSourceSlug.make(from: "!!!") == "")
        #expect(CustomSourceSlug.unique(from: "!!!", taken: []) == "source")
        #expect(CustomSourceSlug.unique(from: "Amp", taken: ["amp", "amp-2"]) == "amp-3")
        #expect(CustomSourceSlug.isValid("amp-2"))
        #expect(!CustomSourceSlug.isValid("../amp"))
        #expect(!CustomSourceSlug.isValid("Amp"))
    }

    @Test("an icon is stored as one string and never escapes the shared folder")
    func icons() {
        #expect(CustomSourceIcon(rawValue: "sf:bolt.fill") == .symbol("bolt.fill"))
        #expect(CustomSourceIcon(rawValue: "png:provider-x-icon-ab.png") == .image(file: "provider-x-icon-ab.png"))
        #expect(CustomSourceIcon(rawValue: "png:../../etc/passwd") == .initial)
        #expect(CustomSourceIcon(rawValue: "whatever") == .initial)
        for icon in [CustomSourceIcon.initial, .symbol("cpu"), .image(file: "a.png")] {
            #expect(CustomSourceIcon(rawValue: icon.rawValue) == icon)
        }
        for glyph in [ProviderGlyphShape.rosette, .asterisk, .symbol("cpu"), .image(file: "a.png"), .initial("A")] {
            #expect(ProviderGlyphShape(indexValue: glyph.indexValue) == glyph)
        }
    }
}
