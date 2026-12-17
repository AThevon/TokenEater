import Testing
import Foundation

/// The provider-neutral windows model must give Codex exactly what Codex's own
/// types give it today, so Codex can later move onto it with no visible change.
@Suite("ProviderWindowResolver + Codex adapter")
struct ProviderWindowResolverTests {

    // MARK: - Equivalence with CodexWindowResolver

    enum JSONFixture: String, CaseIterable, Sendable {
        case prolite, plus, apiKey, limitReached, enterpriseSpendControl, promax, monthlyWindow

        var json: String {
            switch self {
            case .prolite: return CodexFixtures.proliteJSON
            case .plus: return CodexFixtures.plusJSON
            case .apiKey: return CodexFixtures.apiKeyJSON
            case .limitReached: return CodexFixtures.limitReachedJSON
            case .enterpriseSpendControl: return CodexFixtures.enterpriseSpendControlJSON
            case .promax: return CodexFixtures.promaxJSON
            case .monthlyWindow: return CodexFixtures.monthlyWindowJSON
            }
        }
    }

    /// Rolling and a workweek with office hours, so both pacing paths run.
    static let schedules: [PacingSchedule] = [
        .rolling,
        PacingSchedule(enabled: true, activeDays: PacingSchedule.workweek, hoursEnabled: true, startHour: 9, endHour: 18),
    ]

    /// Before the fixtures' resets (they sit around 1 789 000 000), and after
    /// them, so live countdowns and "now" both get compared.
    static let instants: [Date] = [
        Date(timeIntervalSince1970: 1_788_995_000),
        Date(timeIntervalSince1970: 1_788_600_000),
        Date(timeIntervalSince1970: 1_790_500_000),
    ]

    @Test("every recorded Codex payload resolves to the same windows", arguments: JSONFixture.allCases)
    func recordedFixturesMatch(_ fixture: JSONFixture) {
        expectSameResolution(CodexFixtures.decode(fixture.json), "\(fixture)")
    }

    @Test("built Codex payloads (idle, hot, reversed, odd lengths) resolve to the same windows")
    func builtUsagesMatch() {
        let base = Date(timeIntervalSince1970: 1_788_995_000)
        let usages: [(String, CodexUsageResponse)] = [
            ("idle session", CodexFixtures.usage(
                primary: CodexFixtures.window(usedPercent: 0, windowSeconds: 18_000, resetAfterSeconds: 18_000, resetAt: base.addingTimeInterval(18_000)),
                secondary: CodexFixtures.window(usedPercent: 0, windowSeconds: 604_800, resetAfterSeconds: 604_800, resetAt: base.addingTimeInterval(604_800))
            )),
            ("hot session", CodexFixtures.usage(
                primary: CodexFixtures.window(usedPercent: 90, windowSeconds: 18_000, resetAfterSeconds: 14_400, resetAt: base.addingTimeInterval(14_400))
            )),
            ("weekly first in payload", CodexFixtures.usage(
                primary: CodexFixtures.window(usedPercent: 10, windowSeconds: 604_800, resetAt: base.addingTimeInterval(500_000)),
                secondary: CodexFixtures.window(usedPercent: 20, windowSeconds: 18_000, resetAt: base.addingTimeInterval(3_600))
            )),
            ("12h and 3d windows", CodexFixtures.usage(
                primary: CodexFixtures.window(usedPercent: 33.4, windowSeconds: 259_200, resetAt: base.addingTimeInterval(100_000)),
                secondary: CodexFixtures.window(usedPercent: 71.6, windowSeconds: 43_200, resetAt: base.addingTimeInterval(20_000))
            )),
            ("daily and yearly windows", CodexFixtures.usage(
                primary: CodexFixtures.window(usedPercent: 5, windowSeconds: 86_400, resetAt: base.addingTimeInterval(40_000)),
                secondary: CodexFixtures.window(usedPercent: 50, windowSeconds: 365 * 86_400, resetAt: base.addingTimeInterval(9_000_000))
            )),
            ("unknown length", CodexFixtures.usage(
                primary: CodexRateWindow(usedPercent: 12, limitWindowSeconds: 0, resetAfterSeconds: nil, resetAt: nil)
            )),
            ("no reset date", CodexFixtures.usage(
                primary: CodexRateWindow(usedPercent: 40, limitWindowSeconds: 18_000, resetAfterSeconds: 3_000, resetAt: nil)
            )),
        ]
        for (name, usage) in usages {
            expectSameResolution(usage, name)
        }
    }

    @Test("each Codex model pool resolves like a payload of its own")
    func modelPoolsMatch() throws {
        let usage = CodexFixtures.decode(CodexFixtures.proliteJSON)
        let payload = ProviderPayload(codex: usage)
        let pool = try #require(usage.additionalRateLimits.first)
        let now = Self.instants[0]

        let codex = CodexWindowResolver.windows(in: CodexUsageResponse(rateLimit: pool.rateLimit), now: now)
        let generic = ProviderWindowResolver.windows(payload.windows(forModel: "codex_bengalfox"), now: now)

        expectSame(codex, generic, "Spark pool")
        #expect(generic.map(\.id) == ["model:codex_bengalfox/session", "model:codex_bengalfox/weekly"])
        #expect(generic.allSatisfy { $0.title == "GPT-5.3-Codex-Spark" })
    }

    // MARK: - Cadence bands

    @Test("cadence at each band edge")
    func cadenceBandEdges() {
        let hour = 3600, day = 86_400
        let expected: [(Int, WindowCadence)] = [
            (-1, .other), (0, .other), (1, .session), (6 * hour, .session), (6 * hour + 1, .other),
            (20 * hour - 1, .other), (20 * hour, .daily), (day, .daily), (30 * hour, .daily), (30 * hour + 1, .other),
            (5 * day - 1, .other), (5 * day, .weekly), (7 * day, .weekly), (10 * day, .weekly), (10 * day + 1, .other),
            (25 * day - 1, .other), (25 * day, .monthly), (28 * day, .monthly), (31 * day, .monthly),
            (35 * day, .monthly), (35 * day + 1, .other), (365 * day, .other),
        ]
        for (seconds, cadence) in expected {
            #expect(WindowCadence.classify(seconds: seconds) == cadence, "\(seconds)s")
            #expect(CodexWindowKind(cadence) == CodexWindowKind.classify(seconds: seconds), "\(seconds)s")
        }
    }

    @Test("session and weekly bands are Codex's, to the second")
    func bandsMatchCodexEverywhere() {
        var seconds = -600
        while seconds <= 40 * 86_400 {
            #expect(CodexWindowKind(WindowCadence.classify(seconds: seconds)) == CodexWindowKind.classify(seconds: seconds), "\(seconds)s")
            seconds += 600
        }
    }

    @Test("an unknown or unnamed length is .other, with a duration or generic label")
    func unknownDurationIsOther() {
        let zero = ProviderWindow(id: "x", usedPercent: 5, resetsAt: nil, duration: 0)
        #expect(zero.cadence == .other)
        #expect(zero.cadence.label(for: 0) == String(localized: "window.unknown"))

        let twelveHours = ProviderWindow(id: "y", usedPercent: 5, resetsAt: nil, duration: 43_200)
        #expect(twelveHours.cadence == .other)
        #expect(twelveHours.cadence.label(for: 43_200) == "12h")

        // Daily and monthly keep a duration label, as Codex shows them today.
        #expect(WindowCadence.daily.label(for: 86_400) == "1d")
        #expect(WindowCadence.monthly.label(for: 30 * 86_400) == "30d")
        #expect(WindowCadence.weekly.label(for: 604_800) == String(localized: "window.weekly"))
    }

    // MARK: - Payload shapes

    @Test("a weekly-only plan's primary window is its week")
    func weeklyOnlyPlan() {
        let payload = ProviderPayload(codex: CodexFixtures.decode(CodexFixtures.proliteJSON))
        #expect(payload.accountWideWindows.map(\.id) == ["weekly"])
        #expect(payload.accountWideWindows.first?.cadence == .weekly)

        let resolved = ProviderWindowResolver.windows(in: payload, now: Self.instants[0])
        #expect(resolved.map(\.cadence) == [.weekly])
        #expect(resolved.first?.pct == 18)
    }

    @Test("idle windows stay idle through the adapter and the resolver")
    func idleWindows() {
        let now = Self.instants[0]
        let usage = CodexFixtures.usage(
            primary: CodexFixtures.window(usedPercent: 0, windowSeconds: 18_000, resetAfterSeconds: 18_000, resetAt: now.addingTimeInterval(18_000)),
            secondary: CodexFixtures.window(usedPercent: 0, windowSeconds: 604_800, resetAfterSeconds: 300_000, resetAt: now.addingTimeInterval(300_000))
        )
        let resolved = ProviderWindowResolver.windows(in: ProviderPayload(codex: usage), now: now)
        #expect(resolved.map(\.isIdle) == [true, false])
    }

    @Test("account-wide windows are named after their cadence, in any payload order")
    func accountWideIDs() {
        let reversed = ProviderPayload(codex: CodexFixtures.usage(
            primary: CodexFixtures.window(usedPercent: 10, windowSeconds: 604_800, resetAt: Date()),
            secondary: CodexFixtures.window(usedPercent: 20, windowSeconds: 18_000, resetAt: Date())
        ))
        #expect(reversed.windows.map(\.id) == ["weekly", "session"])
        #expect(ProviderWindowResolver.windows(in: reversed).map(\.id) == ["session", "weekly"])

        let monthly = ProviderPayload(codex: CodexFixtures.decode(CodexFixtures.monthlyWindowJSON))
        #expect(monthly.windows.map(\.id) == ["session", "monthly"])
        #expect(monthly.windows.allSatisfy { $0.isAccountWide })
    }

    @Test("two windows of one cadence get their length in the id")
    func sharedCadenceIDs() {
        let payload = ProviderPayload(codex: CodexFixtures.usage(
            primary: CodexFixtures.window(usedPercent: 1, windowSeconds: 43_200, resetAt: Date()),
            secondary: CodexFixtures.window(usedPercent: 2, windowSeconds: 259_200, resetAt: Date())
        ))
        #expect(payload.windows.map(\.id) == ["other-43200", "other-259200"])
    }

    @Test("model-scoped ids carry the model, slashes in it included")
    func modelScopedIDs() {
        let payload = ProviderPayload(codex: CodexFixtures.decode(CodexFixtures.proliteJSON))
        let scoped = payload.windows.filter { !$0.isAccountWide }
        #expect(scoped.map(\.id) == ["model:codex_bengalfox/session", "model:codex_bengalfox/weekly"])
        #expect(scoped.allSatisfy { $0.modelID == "codex_bengalfox" && $0.additionalName == nil })

        let gemini = ProviderWindow(
            id: ProviderWindow.modelScopedID(model: "models/gemini-2.5-pro", window: "daily"),
            usedPercent: 3, resetsAt: nil, duration: 86_400
        )
        #expect(gemini.id == "model:models/gemini-2.5-pro/daily")
        #expect(gemini.modelID == "models/gemini-2.5-pro")
        #expect(!gemini.isAccountWide)
    }

    @Test("a pool that names no model is an additional pool, keyed by position")
    func namelessPool() {
        let usage = CodexUsageResponse(
            rateLimit: CodexRateLimit(primaryWindow: CodexRateWindow(usedPercent: 1, limitWindowSeconds: 18_000)),
            additionalRateLimits: [
                CodexAdditionalRateLimit(rateLimit: CodexRateLimit(primaryWindow: CodexRateWindow(usedPercent: 2, limitWindowSeconds: 18_000))),
            ]
        )
        let payload = ProviderPayload(codex: usage)
        #expect(payload.windows.map(\.id) == ["session", "additional:0/session"])
        #expect(payload.windows.last?.additionalName == "0")
        #expect(payload.windows.last?.modelID == nil)
        #expect(payload.accountWideWindows.count == 1)
    }

    @Test("plan, limit and emptiness come over from the Codex response")
    func payloadFields() {
        let plus = ProviderPayload(codex: CodexFixtures.decode(CodexFixtures.plusJSON))
        #expect(plus.planLabel == "PLUS")
        #expect(!plus.limitReached)

        let apiKey = ProviderPayload(codex: CodexFixtures.decode(CodexFixtures.apiKeyJSON))
        #expect(apiKey.planLabel == nil)
        #expect(apiKey.windows.isEmpty)
        #expect(apiKey.footerFacts.isEmpty)

        let blocked = ProviderPayload(codex: CodexFixtures.decode(CodexFixtures.limitReachedJSON))
        #expect(blocked.limitReached)
        #expect(blocked.planLabel == "PRO")
    }

    @Test("a payload survives a JSON round trip")
    func codableRoundTrip() throws {
        let payload = ProviderPayload(codex: CodexFixtures.decode(CodexFixtures.proliteJSON))
        let data = try JSONEncoder().encode(payload)
        #expect(try JSONDecoder().decode(ProviderPayload.self, from: data) == payload)
    }

    // MARK: - Footer facts

    @Test("footer facts say what CodexFooterPills says, in the same order and tone")
    func footerFacts() {
        let en = Locale(identifier: "en_US")

        let plus = ProviderPayload(codex: CodexFixtures.decode(CodexFixtures.plusJSON), locale: en)
        #expect(plus.footerFacts == [
            FooterFact(id: "credits", symbol: "creditcard",
                       value: String(format: String(localized: "codex.credits.balance"), "12.50"), tone: .neutral),
        ])

        // One reset banked, and credits off: only the reset shows.
        let prolite = ProviderPayload(codex: CodexFixtures.decode(CodexFixtures.proliteJSON), locale: en)
        #expect(prolite.footerFacts == [
            FooterFact(id: "resets", symbol: "arrow.counterclockwise",
                       value: String(localized: "widget.codex.reset.single"), tone: .attention),
        ])

        let none = ProviderPayload(codex: CodexUsageResponse(
            credits: CodexCredits(hasCredits: true, unlimited: true), resetCreditsAvailable: 0
        ))
        #expect(none.footerFacts == [
            FooterFact(id: "resets", symbol: "arrow.counterclockwise",
                       value: String(format: String(localized: "widget.codex.resets"), 0), tone: .neutral),
            FooterFact(id: "credits", symbol: "creditcard",
                       value: String(localized: "codex.credits.unlimited"), tone: .neutral),
        ])

        let capped = ProviderPayload(codex: CodexUsageResponse(
            credits: CodexCredits(hasCredits: true, overageLimitReached: true, balance: "3"), resetCreditsAvailable: 4
        ))
        #expect(capped.footerFacts == [
            FooterFact(id: "resets", symbol: "arrow.counterclockwise",
                       value: String(format: String(localized: "widget.codex.resets"), 4), tone: .attention),
            FooterFact(id: "credits", symbol: "exclamationmark.circle",
                       value: String(localized: "codex.credits.cap"), tone: .attention),
        ])
    }

    @Test("the credit balance is written the locale's way")
    func footerFactLocale() {
        let payload = ProviderPayload(codex: CodexFixtures.decode(CodexFixtures.plusJSON), locale: Locale(identifier: "fr_FR"))
        #expect(payload.footerFacts.first?.value == String(format: String(localized: "codex.credits.balance"), "12,50"))
    }

    // MARK: - Credentials

    @Test("every Codex credentials state round-trips and reads the same")
    func authStateRoundTrip() {
        let expiry = Date(timeIntervalSince1970: 1_789_000_000)
        let states: [CodexAuthState] = [
            .notInstalled,
            .noCredentials,
            .apiKeyOnly,
            .chatgpt(accountId: "acct-1", planType: "plus", expiresAt: expiry),
            .chatgpt(accountId: nil, planType: nil, expiresAt: nil),
            .chatgpt(accountId: "acct-2", planType: "prolite", expiresAt: nil),
        ]
        for codex in states {
            let generic = ProviderAuthState(codex: codex)
            #expect(CodexAuthState(generic) == codex)
            #expect(generic.isTrackable == codex.isTrackable)
            #expect(generic.isInstalled == codex.isInstalled)
            #expect(generic.expiresAt == codex.expiresAt)
            #expect(CodexPlanType(rawPlan: generic.planType) == codex.planType)
            for now in [expiry.addingTimeInterval(-1), expiry, expiry.addingTimeInterval(1)] {
                #expect(generic.isExpired(now: now) == codex.isExpired(now: now))
            }
        }
        #expect(ProviderAuthState(codex: .apiKeyOnly) == .untrackableLogin(kind: "apiKey"))
    }

    // MARK: - Wording

    /// The generic labels use their own keys, `window.weekly` and
    /// `window.unknown`, where Codex uses `codex.window.*`. The test host does
    /// not always load the app's strings (a key then reads as itself), so the
    /// equivalence tests swap the generic word for Codex's, and this test
    /// proves the two keys hold the same text in every language.
    static let wordingPairs = [
        ("window.weekly", "codex.window.weekly"),
        ("window.unknown", "codex.window.unknown"),
    ]

    static func codexWording(_ label: String) -> String {
        for (generic, codex) in wordingPairs where label == String(localized: String.LocalizationValue(generic)) {
            return String(localized: String.LocalizationValue(codex))
        }
        return label
    }

    @Test("the generic window words read like Codex's in every language")
    func wordingMatchesCodex() throws {
        let shared = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Shared")
        for language in ["en", "fr"] {
            let file = shared.appendingPathComponent("\(language).lproj/Localizable.strings")
            let strings = try #require(NSDictionary(contentsOf: file) as? [String: String], "\(language)")
            for (generic, codex) in Self.wordingPairs {
                #expect(strings[generic] != nil, "\(language) \(generic)")
                #expect(strings[generic] == strings[codex], "\(language) \(generic)")
            }
        }
    }

    // MARK: - Helpers

    private func expectSameResolution(_ usage: CodexUsageResponse, _ context: String) {
        let payload = ProviderPayload(codex: usage)
        for now in Self.instants {
            for schedule in Self.schedules {
                for margin in [10.0, 25.0] {
                    let codex = CodexWindowResolver.windows(in: usage, margin: margin, schedule: schedule, now: now)
                    let generic = ProviderWindowResolver.windows(in: payload, margin: margin, schedule: schedule, now: now)
                    expectSame(codex, generic, "\(context) at \(now.timeIntervalSince1970), margin \(margin)")
                }
            }
        }
    }

    private func expectSame(_ codex: [CodexWindowSnapshot], _ generic: [ProviderWindowSnapshot], _ context: String) {
        #expect(codex.count == generic.count, "\(context)")
        for (c, g) in zip(codex, generic) {
            #expect(CodexWindowKind(g.cadence) == c.kind, "\(context)")
            #expect(g.pct == c.pct, "\(context)")
            #expect(g.utilization == c.utilization, "\(context)")
            #expect(g.resetDate == c.resetDate, "\(context)")
            #expect(g.windowDuration == c.windowDuration, "\(context)")
            #expect(g.isIdle == c.isIdle, "\(context)")
            #expect(g.relativeReset == c.relativeReset, "\(context)")
            #expect(g.absoluteReset == c.absoluteReset, "\(context)")
            #expect(g.pacing == c.pacing, "\(context)")
            #expect(Self.codexWording(g.label) == c.label, "\(context)")
            #expect(Self.codexWording(g.heroLabel) == c.kind.heroLabel(for: c.windowDuration), "\(context)")
            #expect(g.metricSnapshot.pct == c.metricSnapshot.pct, "\(context)")
            #expect(g.metricSnapshot.utilization == c.metricSnapshot.utilization, "\(context)")
            #expect(g.metricSnapshot.resetsAt == c.metricSnapshot.resetsAt, "\(context)")
            #expect(g.metricSnapshot.windowDuration == c.metricSnapshot.windowDuration, "\(context)")
        }
    }
}
