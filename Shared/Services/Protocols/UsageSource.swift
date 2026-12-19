import Foundation

/// Where one provider's usage comes from, as `ProviderUsageStore` drives it.
///
/// A source owns everything provider-shaped: reading the login, calling the
/// usage endpoint, turning the answer into a `ProviderPayload`, and the cache
/// the widget reads. The store owns everything else (when to poll, backoff,
/// the generation counter, the one reread after a 401, error states), so every
/// provider gets the same refresh behaviour by construction.
///
/// The Keychain rule of AGENTS.md holds for every source: `authState()`,
/// `currentCredential()` and `credentialsChanged()` run on automatic paths
/// (launch, wake, the refresh tick), so none of them may read a Keychain
/// item's data under TokenEater's own identity, or prompt in any other way.
/// A source also never writes or refreshes a credential.
///
/// The store calls those three off the main actor (`ProviderUsageStore.offMain`),
/// so a source may block in them (a `/usr/bin/security` read), and must be
/// safe to call from a background thread.
///
/// One protocol for every source, and one mock (`MockUsageSource`); each
/// provider's conformance (`CodexUsageSource`) wraps that provider's own
/// services, which keep their protocols and mocks.
protocol UsageSource: AnyObject, Sendable {
    var descriptor: ProviderDescriptor { get }

    // MARK: Credentials

    /// What the source finds when it looks for a login, read fresh and
    /// silently. Never carries a token.
    func authState() -> ProviderAuthState
    /// The login to call with, from the source's in-memory cache; the disk
    /// is read only when the cache is empty. Nil when there is no trackable
    /// login.
    func currentCredential() -> UsageCredential?
    /// Drops the cached login, so the next `currentCredential()` reads the
    /// disk again (after a 401, or when the login's file changed).
    func invalidateCredentials()
    /// Re-reads the login, bypassing the cache. True only when a usable
    /// token replaced another one (the tool rotated it, or the user logged
    /// into another account).
    func credentialsChanged() -> Bool
    /// The files whose change means the login changed, for the file watcher.
    var watchedPaths: [URL] { get }
    /// Whether the provider's own tool is on this Mac, judged from files
    /// alone (no secret, no process): enough, with a usable login, for the
    /// app to offer tracking unasked. A login another tool shares (gh's,
    /// for GitHub Copilot) is not such a sign. True by default: for most
    /// providers a usable login is the sign.
    func suggestsTracking() -> Bool

    // MARK: Usage

    /// One usage call with `credential`. Writes the reading to the widget's
    /// cache before returning, as the repositories always have: the store
    /// clears that cache when the answer arrives for a generation it has
    /// since left. Throws `APIError` for what the store reacts to (an
    /// unauthorized token, a rate limit), anything else for a plain failure.
    func fetch(with credential: UsageCredential, proxy: ProxyConfig?) async throws -> UsageReading
    /// The Settings check: one call, answered in words.
    func testConnection(proxy: ProxyConfig?) async -> ConnectionTestResult
    /// The endpoint named in the diagnostic when a failure is not an
    /// `APIError` and so carries none of its own.
    var usageEndpoint: String { get }

    // MARK: Widget cache

    /// The last reading the cache holds, read through the source's in-memory
    /// copy of the file (see `invalidateCache()`).
    func cachedReading() -> CachedUsageReading?
    /// Forgets the in-memory copy of the cache file, so the next read goes to
    /// the disk.
    func invalidateCache()
    /// Mirrors the tracking switch for the widget. Turning it off also drops
    /// the cached reading, so a provider switched off leaves no numbers.
    func setCacheEnabled(_ enabled: Bool)
    func setCachePacingMargin(_ margin: Double)
    /// Drops the cached reading and keeps the switch and the margin.
    func clearCache()

    // MARK: History

    /// The folders holding the provider's own transcripts, for History
    /// (`ProviderUsageStore.transcriptSource`). Empty for a provider that
    /// keeps none.
    var transcriptRoots: [URL] { get }
    /// How those transcripts are written, which picks the parser. Nil when
    /// the app has no parser for them: the provider then adds no History leg.
    var transcriptFormat: TranscriptFormat? { get }

    // MARK: Cadence

    /// True for a source that reads a local file rather than calling a
    /// service: a retry gains nothing from the store's faster polling, so
    /// the store never switches to it, and no timer runs faster than the
    /// regular refresh.
    var readsLocally: Bool { get }

    // MARK: Login words

    /// The command that signs in to the login the source reads right now,
    /// for the screens that hand it over. The descriptor's
    /// (`ProviderSetup.loginCommand`) unless the source reads more than one
    /// tool's login (Gemini: `agy` or `gemini`).
    var loginCommand: String { get }
    /// The source's own sentence for an expired login, when the shared one
    /// ("Your X login expired. Run Y to sign in again.") would mislead. Nil
    /// for the shared one.
    var expiredLoginHint: String? { get }
    /// Whether a login that stops working is worth a notification. False for
    /// a tool whose token lapses between uses as a matter of course (Gemini
    /// CLI's lasts an hour and is renewed only when it runs): the dashboard
    /// and the card say what to run, an alert every hour would not.
    var sendsLoginAlerts: Bool { get }
}

extension UsageSource {
    func suggestsTracking() -> Bool { true }
    var transcriptFormat: TranscriptFormat? { nil }
    var readsLocally: Bool { false }
    var loginCommand: String { descriptor.setup.loginCommand }
    var expiredLoginHint: String? { nil }
    var sendsLoginAlerts: Bool { true }
}
