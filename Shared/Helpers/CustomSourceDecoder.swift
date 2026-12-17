import Foundation

/// Reads a custom source file (`~/.tokeneater/sources/<slug>.json`, schema v1,
/// see `docs/custom-sources.md`) and says exactly what is wrong when it can
/// not.
///
/// Read by hand rather than through `Codable`, so a problem names its field
/// as a JSON path (`windows[0].percent`) with the value found, which is what
/// lets the guided screen say "`windows[0].percent` is 120, it must be
/// between 0 and 100" instead of "the data couldn't be read". It is lenient
/// where a script easily slips and the meaning stays clear (numbers written
/// as strings, `null` for an absent field, Unix timestamps, an id left out)
/// and strict where a guess could show a wrong number (a percentage out of
/// range, a date with no time zone). Unknown fields are ignored, so a newer
/// script never breaks an older app.
enum CustomSourceDecoder {

    static let supportedVersion = 1
    /// More windows than a menu bar or a popover can hold; the rest is cut.
    static let maxWindows = 20
    static let maxIDLength = 64
    static let maxLabelLength = 40

    // MARK: - Reading

    /// The file at `url`: `.invalid([.missing])` when there is none.
    static func read(contentsOf url: URL) -> CustomSourceReadResult {
        guard FileManager.default.fileExists(atPath: url.path) else { return .invalid([.missing]) }
        guard let data = try? Data(contentsOf: url) else { return .invalid([.unreadable]) }
        return decode(data)
    }

    static func decode(_ data: Data) -> CustomSourceReadResult {
        let trimmed = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .invalid([.empty]) }

        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            return .invalid([.notJSON(line: errorLine(error))])
        }
        guard let root = object as? [String: Any] else { return .invalid([.notAnObject]) }

        var issues: [CustomSourceIssue] = []

        // version: absent reads as 1, a later one is refused.
        if let raw = present(root["version"]) {
            if let version = number(raw) {
                if Int(version) > supportedVersion { issues.append(.newerVersion(Int(version))) }
            } else {
                issues.append(.notANumber(field: "version"))
            }
        }

        // updatedAt: required, it is what says whether the numbers are fresh.
        var updatedAt: Date?
        if let raw = present(root["updatedAt"]) {
            switch date(raw, field: "updatedAt") {
            case .success(let value): updatedAt = value
            case .failure(let issue): issues.append(issue)
            }
        } else {
            issues.append(.missingField("updatedAt"))
        }

        let refreshSeconds = present(root["refreshSeconds"]).flatMap(number).flatMap { $0 > 0 ? $0 : nil }

        // windows
        var windows: [CustomSourceWindow] = []
        if let raw = present(root["windows"]) {
            if let list = raw as? [Any] {
                var usedIDs = Set<String>()
                for (index, item) in list.prefix(maxWindows).enumerated() {
                    switch window(item, index: index) {
                    case .success(var window):
                        window = uniqued(window, among: &usedIDs)
                        windows.append(window)
                    case .failure(let found):
                        issues.append(contentsOf: found.issues)
                    }
                }
            } else {
                issues.append(.notAList(field: "windows"))
            }
        }

        // balance
        var balance: CustomSourceBalance?
        if let raw = present(root["balance"]) {
            if let object = raw as? [String: Any] {
                if let valueRaw = present(object["value"]) {
                    if let value = number(valueRaw) {
                        balance = CustomSourceBalance(
                            label: text(object["label"], max: maxLabelLength),
                            value: value,
                            unit: text(object["unit"], max: 12)
                        )
                    } else {
                        issues.append(.notANumber(field: "balance.value"))
                    }
                } else {
                    issues.append(.missingField("balance.value"))
                }
            } else {
                issues.append(.notAnObjectField(field: "balance"))
            }
        }

        let errorText = text(root["error"], max: 300)

        guard issues.isEmpty, let updatedAt else { return .invalid(issues) }
        if windows.isEmpty, balance == nil, errorText == nil { return .invalid([.nothingToShow]) }

        return .valid(CustomSourceDocument(
            name: text(root["name"], max: 60),
            icon: text(root["icon"], max: 160),
            plan: text(root["plan"], max: 30),
            updatedAt: updatedAt,
            refreshSeconds: refreshSeconds,
            windows: windows,
            balance: balance,
            error: errorText
        ))
    }

    // MARK: - Windows

    private struct WindowIssues: Error { let issues: [CustomSourceIssue] }

    private static func window(_ item: Any, index: Int) -> Result<CustomSourceWindow, WindowIssues> {
        let path = "windows[\(index)]"
        guard let object = item as? [String: Any] else {
            return .failure(WindowIssues(issues: [.notAnObjectField(field: path)]))
        }
        var issues: [CustomSourceIssue] = []

        let label = text(object["label"], max: maxLabelLength)
        var id = text(object["id"], max: maxIDLength).map(sanitizedID) ?? ""
        if id.isEmpty { id = label.map { CustomSourceSlug.make(from: $0) } ?? "" }
        if id.isEmpty { id = "window-\(index + 1)" }

        var percent: Double?
        if let raw = present(object["percent"]) {
            if let value = number(raw) {
                if (0...100).contains(value) {
                    percent = value
                } else {
                    issues.append(.percentOutOfRange(field: path + ".percent", value: value))
                }
            } else {
                issues.append(.notANumber(field: path + ".percent"))
            }
        } else if present(object["used"]) != nil || present(object["limit"]) != nil {
            let used = present(object["used"])
            let limit = present(object["limit"])
            switch (used.map(number), limit.map(number)) {
            case (nil, _):
                issues.append(.missingField(path + ".used"))
            case (_, nil):
                issues.append(.missingField(path + ".limit"))
            case (.some(nil), _):
                issues.append(.notANumber(field: path + ".used"))
            case (_, .some(nil)):
                issues.append(.notANumber(field: path + ".limit"))
            case (.some(.some(let used)), .some(.some(let limit))):
                if used < 0 {
                    issues.append(.negative(field: path + ".used", value: used))
                } else if limit <= 0 {
                    issues.append(.notPositive(field: path + ".limit", value: limit))
                } else {
                    // Overage reads as full, never past it.
                    percent = min(100, used / limit * 100)
                }
            }
        } else {
            issues.append(.needsPercent(field: path))
        }

        var resetsAt: Date?
        if let raw = present(object["resetsAt"]) {
            switch date(raw, field: path + ".resetsAt") {
            case .success(let value): resetsAt = value
            case .failure(let issue): issues.append(issue)
            }
        }

        var windowSeconds: TimeInterval?
        if let raw = present(object["windowSeconds"]) {
            if let value = number(raw) {
                if value > 0 {
                    windowSeconds = value
                } else {
                    issues.append(.notPositive(field: path + ".windowSeconds", value: value))
                }
            } else {
                issues.append(.notANumber(field: path + ".windowSeconds"))
            }
        }

        guard issues.isEmpty, let percent else { return .failure(WindowIssues(issues: issues)) }
        return .success(CustomSourceWindow(
            id: id, label: label, percent: percent, resetsAt: resetsAt, windowSeconds: windowSeconds
        ))
    }

    /// Two windows with one id would point every layout at the first: the
    /// second becomes `<id>-2`.
    private static func uniqued(_ window: CustomSourceWindow, among used: inout Set<String>) -> CustomSourceWindow {
        var id = window.id
        var index = 2
        while used.contains(id) {
            id = "\(window.id)-\(index)"
            index += 1
        }
        used.insert(id)
        guard id != window.id else { return window }
        return CustomSourceWindow(
            id: id, label: window.label, percent: window.percent,
            resetsAt: window.resetsAt, windowSeconds: window.windowSeconds
        )
    }

    /// No whitespace or control characters, which a window reference refuses.
    private static func sanitizedID(_ raw: String) -> String {
        var out = ""
        for scalar in raw.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                if !out.hasSuffix("-") { out.append("-") }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    // MARK: - Values

    /// Nil for an absent key and for `null`.
    private static func present(_ value: Any?) -> Any? {
        guard let value, !(value is NSNull) else { return nil }
        return value
    }

    /// A number, or a string holding one. `true` is not a number, even
    /// though `JSONSerialization` hands it back as one.
    static func number(_ value: Any) -> Double? {
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let double = number.doubleValue
            return double.isFinite ? double : nil
        }
        if let string = value as? String {
            let cleaned = string.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")
            guard let double = Double(cleaned), double.isFinite else { return nil }
            return double
        }
        return nil
    }

    /// Trimmed, capped, nil when empty or not a string.
    private static func text(_ value: Any?, max: Int) -> String? {
        guard let string = present(value) as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.count > max ? String(trimmed.prefix(max)) : trimmed
    }

    /// ISO 8601 with a time zone (`Z` or an offset, fractional seconds or
    /// not), or Unix time in seconds or milliseconds.
    static func date(_ value: Any, field: String) -> Result<Date, CustomSourceIssue> {
        if let seconds = number(value), !(value is String) {
            // Milliseconds are past year 5000 read as seconds.
            let interval = seconds > 100_000_000_000 ? seconds / 1000 : seconds
            guard interval > 0 else { return .failure(.badDate(field: field, value: String(describing: value))) }
            return .success(Date(timeIntervalSince1970: interval))
        }
        guard let string = (value as? String)?.trimmingCharacters(in: .whitespaces), !string.isEmpty else {
            return .failure(.badDate(field: field, value: String(describing: value)))
        }
        if let date = isoDate(string) { return .success(date) }
        // A plain number in a string: Unix time.
        if let seconds = Double(string), seconds > 0 {
            return .success(Date(timeIntervalSince1970: seconds > 100_000_000_000 ? seconds / 1000 : seconds))
        }
        // A date and time with no zone: which one is meant cannot be told.
        if isoDate(string + "Z") != nil {
            return .failure(.dateWithoutTimeZone(field: field, value: string))
        }
        return .failure(.badDate(field: field, value: string))
    }

    private static func isoDate(_ string: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: string) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }
        // A space instead of the `T`, as `date` and SQL print it.
        if string.count > 10, string[string.index(string.startIndex, offsetBy: 10)] == " " {
            var swapped = string
            swapped.replaceSubrange(swapped.index(swapped.startIndex, offsetBy: 10)...swapped.index(swapped.startIndex, offsetBy: 10), with: "T")
            return plain.date(from: swapped) ?? fractional.date(from: swapped)
        }
        return nil
    }

    /// The line `JSONSerialization` names in its message ("around line 4").
    private static func errorLine(_ error: Error) -> Int? {
        let nsError = error as NSError
        let description = (nsError.userInfo["NSDebugDescription"] as? String) ?? nsError.localizedDescription
        guard let range = description.range(of: #"line (\d+)"#, options: .regularExpression) else { return nil }
        return Int(description[range].dropFirst(5))
    }

    // MARK: - To the app's model

    /// The windows a valid document gives a `ProviderPayload`. Every window
    /// is the source's own (account wide): a custom source has no model
    /// pools, so an id is never read for a `model:` scope. The id keeps the
    /// file's spelling unless it could be mistaken for a cadence or a scope,
    /// in which case it gets a `w.` prefix.
    ///
    /// - Parameter durations: lengths learnt from earlier readings
    ///   (`CustomSourceCadence`), for windows whose file gives none.
    static func payload(
        from document: CustomSourceDocument,
        durations: [String: TimeInterval] = [:]
    ) -> ProviderPayload {
        let windows = document.windows.map { window in
            ProviderWindow(
                id: windowID(for: window.id),
                title: window.label ?? defaultTitle(for: window.id),
                usedPercent: window.percent,
                resetsAt: window.resetsAt,
                duration: window.windowSeconds ?? durations[window.id] ?? 0
            )
        }
        var facts: [FooterFact] = []
        if let balance = document.balance {
            facts.append(FooterFact(
                id: "balance",
                symbol: "creditcard",
                label: balance.label,
                value: balance.formattedValue
            ))
        }
        return ProviderPayload(
            windows: windows,
            planLabel: document.plan,
            limitReached: false,
            footerFacts: facts
        )
    }

    /// The id a window of the file gets in the app (layouts, alerts).
    static func windowID(for fileID: String) -> String {
        let reserved = WindowCadence(rawValue: fileID) != nil
            || fileID.hasPrefix(ProviderWindow.modelPrefix)
            || fileID.hasPrefix(ProviderWindow.additionalPrefix)
            || fileID.hasPrefix("w.")
        return reserved ? "w." + fileID : fileID
    }

    /// A window with no label is named by its id, unless the id is only a
    /// cadence or a generated one: the length then names it better ("30d").
    private static func defaultTitle(for id: String) -> String? {
        if WindowCadence(rawValue: id) != nil { return nil }
        if id.hasPrefix("window-"), Int(id.dropFirst(7)) != nil { return nil }
        return id
    }
}

/// Learns the length of a window whose file gives no `windowSeconds`, from
/// the distance between two resets it reported: when a window that reset at
/// R0 reports R1 later, the window lasts R1 - R0. Pure: the source keeps what
/// it saw in its cache file.
enum CustomSourceCadence {

    struct Memory: Codable, Equatable, Sendable {
        /// The last reset seen per window id of the file.
        var lastResets: [String: Date] = [:]
        /// The lengths learnt so far, per window id of the file.
        var durations: [String: TimeInterval] = [:]
    }

    /// The memory after seeing `windows`. A jump of less than an hour is a
    /// reset that slid (an idle window), not a new period.
    static func update(_ memory: Memory, with windows: [CustomSourceWindow]) -> Memory {
        var next = memory
        var seen = Set<String>()
        for window in windows {
            seen.insert(window.id)
            guard let reset = window.resetsAt else { continue }
            if window.windowSeconds == nil, let previous = memory.lastResets[window.id] {
                let jump = reset.timeIntervalSince(previous)
                if jump >= 3600 { next.durations[window.id] = jump.rounded() }
            }
            next.lastResets[window.id] = reset
        }
        // Forget windows the file no longer has.
        next.lastResets = next.lastResets.filter { seen.contains($0.key) }
        next.durations = next.durations.filter { seen.contains($0.key) }
        return next
    }
}
