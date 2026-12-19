import Foundation

// MARK: - Report

/// What `agy usage --json` prints: the Antigravity CLI's usage report for the
/// account it is signed in with, documented by Google from agy 1.5.22 on.
///
/// Decoded tolerantly, because the shape is young and spelled two ways: the
/// report wraps its data in `command.data` (`status` must then say
/// `SUCCESS`), or puts the groups at the root, and every field comes in
/// camelCase or snake_case. A bucket's remaining share is a plain
/// `remainingFraction`, or a protobuf oneof (`remaining: {case, value}`).
/// Nothing here is an identity: the report names no account.
struct AntigravityUsageReport: Decodable, Sendable {
    let status: String?
    let command: Command?
    /// The groups of a report that carries no `command` wrapper.
    let groups: [Group]?
    /// What the CLI says went wrong, when it says it in JSON.
    let error: ReportError?

    enum CodingKeys: String, CodingKey {
        case status, command, groups, error
    }

    struct Command: Decodable, Sendable {
        let name: String?
        let data: Payload?

        enum CodingKeys: String, CodingKey {
            case name, data
        }
    }

    struct Payload: Decodable, Sendable {
        let groups: [Group]?

        enum CodingKeys: String, CodingKey {
            case groups
        }
    }

    /// One model family: Gemini, Claude and GPT, or a model with a quota of
    /// its own.
    struct Group: Decodable, Sendable {
        let displayName: String?
        let buckets: [Bucket]

        enum CodingKeys: String, CodingKey {
            case displayName, displayNameSnake = "display_name", name, buckets
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            displayName = try? container.decodeIfPresent(String.self, forKey: .displayName)
                ?? container.decodeIfPresent(String.self, forKey: .displayNameSnake)
                ?? container.decodeIfPresent(String.self, forKey: .name)
            buckets = container.decodeLossyArray(Bucket.self, forKey: .buckets)
        }
    }

    /// One limit of a family: its 5-hour or its weekly allowance.
    struct Bucket: Decodable, Sendable {
        let bucketID: String?
        let displayName: String?
        /// 0 to 1, the share still available. Nil when the report does not
        /// know it: such a limit is unknown, never 0% used.
        let remainingFraction: Double?
        let resetTime: Date?
        let disabled: Bool
        /// `5h`, `weekly`: the window's length in words.
        let window: String?

        enum CodingKeys: String, CodingKey {
            case bucketId, bucketIdSnake = "bucket_id", id
            case displayName, displayNameSnake = "display_name", name
            case remainingFraction, remainingFractionSnake = "remaining_fraction", remaining
            case resetTime, resetTimeSnake = "reset_time"
            case disabled, window
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            bucketID = Self.string(container, [.bucketId, .bucketIdSnake, .id])
            displayName = Self.string(container, [.displayName, .displayNameSnake, .name])
            remainingFraction = GeminiDecoding.number(container, .remainingFraction)
                ?? GeminiDecoding.number(container, .remainingFractionSnake)
                ?? (try? container.decodeIfPresent(Remaining.self, forKey: .remaining)).flatMap(\.fraction)
            resetTime = GeminiDecoding.date(container, .resetTime) ?? GeminiDecoding.date(container, .resetTimeSnake)
            disabled = (try? container.decodeIfPresent(Bool.self, forKey: .disabled)) ?? false
            window = Self.string(container, [.window])
        }

        private static func string(_ container: KeyedDecodingContainer<CodingKeys>, _ keys: [CodingKeys]) -> String? {
            for key in keys {
                if let value = try? container.decodeIfPresent(String.self, forKey: key),
                   !value.trimmingCharacters(in: .whitespaces).isEmpty {
                    return value
                }
            }
            return nil
        }
    }

    /// `remaining` as a oneof (`{"case": "remainingFraction", "value": 0.4}`)
    /// or as an object holding the fraction itself.
    struct Remaining: Decodable, Sendable {
        let fraction: Double?

        enum CodingKeys: String, CodingKey {
            case oneofCase = "case", value
            case remainingFraction, remainingFractionSnake = "remaining_fraction"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let direct = GeminiDecoding.number(container, .remainingFraction)
                ?? GeminiDecoding.number(container, .remainingFractionSnake) {
                fraction = direct
                return
            }
            let oneof = try? container.decodeIfPresent(String.self, forKey: .oneofCase)
            let named = oneof.map { $0 == "remainingFraction" || $0 == "remaining_fraction" } ?? false
            fraction = named ? GeminiDecoding.number(container, .value) : nil
        }
    }

    /// An error as a sentence or as `{"message": ...}`. Only ever matched
    /// against known words, never shown: it can carry account details.
    struct ReportError: Decodable, Sendable {
        let message: String?

        enum CodingKeys: String, CodingKey {
            case message
        }

        init(from decoder: Decoder) throws {
            if let text = try? decoder.singleValueContainer().decode(String.self) {
                message = text
                return
            }
            let container = try decoder.container(keyedBy: CodingKeys.self)
            message = try? container.decodeIfPresent(String.self, forKey: .message)
        }
    }

    // MARK: Reading

    /// What a run printed, read: the windows, or why there are none.
    static func outcome(of data: Data) -> AntigravityOutcome {
        guard let report = try? JSONDecoder().decode(AntigravityUsageReport.self, from: data) else {
            return .failed(.unreadable)
        }
        return report.outcome
    }

    var outcome: AntigravityOutcome {
        if let status, status.uppercased() != "SUCCESS" {
            let words = (error?.message ?? "")
            return .failed(AntigravityFailure.classify(text: words) ?? .unsuccessful(status: status))
        }
        if let command {
            if let name = command.name, name != "usage" { return .failed(.unreadable) }
            guard let groups = command.data?.groups else { return .failed(.unreadable) }
            return .usage(Self.payload(from: groups))
        }
        guard let groups else { return .failed(.unreadable) }
        return .usage(Self.payload(from: groups))
    }

    // MARK: Windows

    /// The families' limits as windows. The Gemini family's are the
    /// account-wide `session` and `weekly`, the ones the gauges, the seeds
    /// and the menu bar show; every other family's are model-scoped
    /// (`model:claude-gpt/session`), titled with the family's name. A
    /// disabled limit, or one with no known share, is left out rather than
    /// drawn as 0%.
    static func payload(from groups: [Group]) -> ProviderPayload {
        let families = groups.filter { group in group.buckets.contains { $0.isKnown } }
        let mainIndex = families.firstIndex { familyTitle($0.displayName) == nil } ?? 0
        var windows: [ProviderWindow] = []
        for (index, family) in families.enumerated() {
            let isMain = index == mainIndex
            let title = familyTitle(family.displayName) ?? (family.displayName ?? "Gemini")
            let slug = familySlug(title)
            for bucket in family.buckets where bucket.isKnown {
                guard let cadence = cadence(of: bucket) else { continue }
                let id = isMain ? cadence.id : ProviderWindow.modelScopedID(model: slug, window: cadence.id)
                guard !windows.contains(where: { $0.id == id }) else { continue }
                let used = (1 - min(max(bucket.remainingFraction ?? 1, 0), 1)) * 100
                windows.append(ProviderWindow(
                    id: id,
                    title: isMain ? nil : title,
                    usedPercent: used,
                    resetsAt: bucket.resetTime,
                    duration: cadence.duration,
                    isIdle: used == 0
                ))
            }
        }
        let blocked = windows.contains { $0.isAccountWide && $0.usedPercent >= 100 }
        return ProviderPayload(windows: windows, limitReached: blocked)
    }

    /// Nil for the Gemini family itself ("Gemini models"), whose windows are
    /// the account's; a name for any other: "Claude/GPT" for the third-party
    /// models' shared pool, the group's own name for a model with its own
    /// quota ("Gemini 4 Argon", which a version number tells apart).
    static func familyTitle(_ name: String?) -> String? {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.contains("gemini"), !trimmed.contains(where: \.isNumber) { return nil }
        if lower.contains("claude") || lower.contains("gpt") { return "Claude/GPT" }
        return trimmed.isEmpty ? nil : trimmed
    }

    static func familySlug(_ title: String) -> String {
        let pieces = title.lowercased().split { !($0.isLetter || $0.isNumber) || !$0.isASCII }
        let slug = pieces.joined(separator: "-")
        return slug.isEmpty ? "family" : String(slug.prefix(48))
    }

    /// The window's length, read from `window` first, then the bucket's id
    /// and name: `5h`, `5-hour`, `session`, `weekly`, `daily`. Nil for a
    /// length the app cannot name, which is left out.
    static func cadence(of bucket: Bucket) -> (id: String, duration: TimeInterval)? {
        let candidates = bucket.window.map { [$0] } ?? [bucket.bucketID, bucket.displayName].compactMap { $0 }
        for candidate in candidates {
            let words = " " + candidate.lowercased()
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "-", with: " ") + " "
            func has(_ alias: String) -> Bool { words.contains(" \(alias) ") }
            if ["5h", "5 hour", "5 hours", "5hr", "five hour", "session"].contains(where: has) {
                return (WindowCadence.session.rawValue, 5 * 3600)
            }
            if ["weekly", "week", "7d", "7 day", "7 days"].contains(where: has) {
                return (WindowCadence.weekly.rawValue, 7 * 86_400)
            }
            if ["daily", "day", "24h", "24 hour"].contains(where: has) {
                return (WindowCadence.daily.rawValue, 86_400)
            }
        }
        return nil
    }
}

extension AntigravityUsageReport.Bucket {
    var isKnown: Bool { !disabled && remainingFraction != nil }
}

// MARK: - Outcome

/// One `agy usage --json` run, read.
enum AntigravityOutcome: Equatable, Sendable {
    case usage(ProviderPayload)
    case failed(AntigravityFailure)
}

/// Why a run gave no usage, sorted into what the user can act on. The CLI's
/// own words are only matched, never shown: they can name the account.
enum AntigravityFailure: Equatable, Sendable {
    /// No `agy` where a GUI app can find one.
    case notInstalled
    /// agy is not signed in, or wants to sign in again.
    case signedOut
    /// agy is signed in with a Gemini API key, which has no usage report.
    case apiKey
    /// An agy older than 1.5.22, which has no `usage` command.
    case outdated
    /// The account is not eligible for Antigravity (country, age, terms).
    case ineligible
    case timedOut
    case launchFailed
    /// A request agy makes failed on the network.
    case network
    /// The report said something other than SUCCESS.
    case unsuccessful(status: String)
    /// Exited with this code, for a reason the output does not say.
    case exited(code: Int32)
    /// Printed something that is not the report.
    case unreadable

    /// A login problem: nothing to gain from asking again before the user
    /// does something.
    var isLoginProblem: Bool {
        switch self {
        case .signedOut, .apiKey, .outdated, .ineligible, .notInstalled: return true
        default: return false
        }
    }

    /// A failed run, from its exit code and what it printed.
    static func classify(exitCode: Int32, stdout: Data, stderr: Data) -> AntigravityFailure {
        let text = [stderr, stdout]
            .map { String(decoding: $0.prefix(65_536), as: UTF8.self) }
            .joined(separator: "\n")
        return classify(text: text) ?? .exited(code: exitCode)
    }

    /// The failure some words describe, nil when they describe none the app
    /// knows.
    static func classify(text: String) -> AntigravityFailure? {
        let lower = text.lowercased()
        func has(_ markers: [String]) -> Bool { markers.contains { lower.contains($0) } }
        if has(["api key", "api-key", "apikey", "gemini_api_key"]) { return .apiKey }
        if has(["select login method", "not logged in", "not signed in", "not logged into", "please log in",
                "please sign in", "login required", "authentication required", "unauthenticated",
                "no credential", "sign in again", "log in again"]) {
            return .signedOut
        }
        if has(["unknown command", "unknown subcommand", "no such command", "unrecognized command",
                "invalid choice", "unexpected argument"]) {
            return .outdated
        }
        if has(["not eligible", "eligibility check failed", "unsupported country", "unsupported region",
                "unsupported location", "does not support google tos"]) {
            return .ineligible
        }
        if has(["timed out", "timeout", "deadline exceeded", "no such host", "connection refused",
                "connection reset", "network is unreachable", "tls", "certificate", "proxy"]) {
            return .network
        }
        return nil
    }
}

// MARK: - Decoding helpers

/// The flexible reads Gemini's two payloads need: numbers that arrive as
/// strings, and times as ISO 8601 or as epoch seconds or milliseconds.
enum GeminiDecoding {
    static func number<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Double? {
        if let value = try? container.decodeIfPresent(Double.self, forKey: key) { return value.isFinite ? value : nil }
        if let text = try? container.decodeIfPresent(String.self, forKey: key),
           let value = Double(text.trimmingCharacters(in: .whitespaces)), value.isFinite {
            return value
        }
        return nil
    }

    static func date<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Date? {
        if let text = try? container.decodeIfPresent(String.self, forKey: key) { return date(text) }
        if let value = try? container.decodeIfPresent(Double.self, forKey: key) { return date(epoch: value) }
        return nil
    }

    static func date(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: trimmed) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: trimmed) { return date }
        return Double(trimmed).flatMap { date(epoch: $0) }
    }

    /// Seconds, or milliseconds past the year 5138 in seconds.
    static func date(epoch value: Double) -> Date? {
        guard value.isFinite, value > 0 else { return nil }
        return Date(timeIntervalSince1970: value > 100_000_000_000 ? value / 1000 : value)
    }
}
