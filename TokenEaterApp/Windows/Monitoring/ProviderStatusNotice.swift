import SwiftUI

/// The one place the dashboard admits that a provider is not answering.
///
/// It used to live inside the Codex section, which the composable dashboard
/// replaced. Blocks render numbers, so an expired token drew a hero at 0%
/// with a cheerful empty grid under it and said nothing at all. A state
/// banner is not a block either: it belongs to no layout, Studio cannot hide
/// it, and it renders above the blocks in every mode.
///
/// Two paths, like every screen: Claude's, read off `UsageStore`, and every
/// other provider's, read off its `ProviderUsageStore`. The two rows under
/// the error belong to the second path: those providers report their windows
/// dynamically, so "connected but no window" and "limit reached" are states
/// Claude's fixed 5h/7d pair cannot be in.
struct ProviderStatusNotice: View {
    let provider: MetricProvider

    @EnvironmentObject private var usageStore: UsageStore
    @EnvironmentObject private var providersStore: ProvidersStore

    var body: some View {
        if provider == .claude {
            ProviderNoticeContent(
                errorMessage: claudeErrorMessage,
                showsLimitReached: false,
                showsNoWindows: false,
                isLoading: usageStore.isLoading,
                retry: {
                    usageStore.handleTokenChange()
                    Task { await usageStore.refresh(force: true) }
                }
            )
        } else if let store = providersStore.store(for: provider) {
            ProviderStoreNotice(store: store)
        }
        // A provider with no store (not registered yet) has nothing to say.
    }

    /// Nil while Claude is fine, and nil as well for the calm case where the
    /// token is momentarily unreadable but a snapshot is still on screen: the
    /// app recovers from that by itself, and an alarm the user cannot act on
    /// is worse than no alarm. An hour after the login expired it no longer
    /// recovers by itself, and the notice says what to do (#268).
    private var claudeErrorMessage: String? {
        if usageStore.errorState == .tokenUnavailable, let since = usageStore.loginExpiredSince {
            let headline = String(format: String(localized: "error.login.expired"),
                                  since.formatted(.relative(presentation: .named)))
            return headline + ". " + usageStore.loginExpiredHint
        }
        if usageStore.isAwaitingRefresh {
            // Old numbers of a config folder whose expiry is unknown, so
            // the hour of calm never ends: say which command renews it,
            // as the greyed, dated numbers above already say it stopped.
            guard usageStore.lastNumbersDate != nil, usageStore.authFailureHint == nil,
                  UsageStore.renewCommand(scope: usageStore.credentialScope,
                                          home: ClaudeConfigDirResolver.realHome()) != nil
            else { return nil }
            return usageStore.loginExpiredHint
        }
        switch usageStore.errorState {
        case .tokenUnavailable:
            if let hint = usageStore.authFailureHint { return hint }
            // The popover's headline first, so both name the same problem.
            let generic = String(localized: "error.banner.reauth") + ". " + String(localized: "error.banner.reauth.hint")
            // A config folder's login is renewed by one command naming
            // that folder: say it now rather than only after the hour of
            // calm, since with no numbers on screen there is no calm to keep.
            guard UsageStore.renewCommand(scope: usageStore.credentialScope,
                                          home: ClaudeConfigDirResolver.realHome()) != nil
            else { return generic }
            return generic + ". " + usageStore.loginExpiredHint
        case .rateLimited:      return String(localized: "error.banner.apiunavailable")
        case .networkError:     return String(localized: "error.network.generic")
        case .none:             return nil
        }
    }
}

/// The notice of a provider other than Claude, kept current by its own
/// store: `ProvidersStore` does not relay its children's changes.
private struct ProviderStoreNotice: View {
    @ObservedObject var store: ProviderUsageStore

    var body: some View {
        ProviderNoticeContent(
            errorMessage: errorMessage,
            showsLimitReached: store.limitReached,
            showsNoWindows: showsNoWindows,
            isLoading: store.isLoading,
            retry: {
                store.handleAuthChange()
                Task { await store.refresh(force: true) }
            }
        )
    }

    /// Calm for the first hour, like Claude's; past it the numbers are
    /// greyed and dated, and this says why.
    private var errorMessage: String? {
        guard !store.isAwaitingRefresh || store.lastNumbersDate != nil else { return nil }
        switch store.errorState {
        case .tokenUnavailable: return ProviderNoticeText.loginProblem(of: store)
        case .rateLimited:      return ProviderNoticeText.rateLimited(store.descriptor)
        case .networkError:     return store.sourceProblem ?? String(localized: "error.network.generic")
        case .none:             return ProviderNoticeText.lateNumbers(of: store)
        }
    }

    /// Connected, answering, and not one window to show. A provider that
    /// declares per-model limits counts those too.
    private var showsNoWindows: Bool {
        store.windowSnapshots.isEmpty
            && store.dashboardModelWindows.isEmpty
            && !store.hasError
            && !store.isLoading
    }
}

/// What the notice says about a provider's login or limits. Codex keeps the
/// sentences it shipped with; every other provider's name and sign-in command
/// come from its descriptor.
enum ProviderNoticeText {
    @MainActor
    static func loginProblem(of store: ProviderUsageStore) -> String {
        if store.descriptor.id == .codex { return store.connectionStatus }
        let descriptor = store.descriptor
        let auth = store.auth
        // The source's own words for an expired login, when it has some
        // (Gemini CLI's token lapses an hour after each run, routinely).
        let expired = store.expiredLoginHint
            ?? withCommand(descriptor, store.loginCommand, "provider.notice.expired", "provider.notice.expired.noCommand")
        if auth.isExpired() || (store.isEnabled && auth.isTrackable) {
            return expired
        }
        switch auth {
        case .notInstalled:
            return withCommand(descriptor, store.loginCommand, "provider.notice.notInstalled", "provider.notice.notInstalled.noCommand")
        case .noCredentials:
            return withCommand(descriptor, store.loginCommand, "provider.notice.noLogin", "provider.notice.noLogin.noCommand")
        case .untrackableLogin:
            return String(format: String(localized: "provider.notice.untrackable"), descriptor.displayName)
        case .signedIn:
            return expired
        }
    }

    /// A source whose numbers have not moved in a day (a custom source whose
    /// script stopped): said once, gently. Before that the greyed, dated
    /// numbers say it on their own.
    @MainActor
    static func lateNumbers(of store: ProviderUsageStore, now: Date = Date()) -> String? {
        guard let since = store.lateSince(now: now), now.timeIntervalSince(since) >= 86_400 else { return nil }
        return String(format: String(localized: "customSource.notice.late"), store.descriptor.displayName)
    }

    static func rateLimited(_ descriptor: ProviderDescriptor) -> String {
        if descriptor.id == .codex { return String(localized: "codex.error.rateLimited") }
        return String(format: String(localized: "provider.notice.rateLimited"), descriptor.displayName)
    }

    /// The sentence naming the provider and the command that signs in, or
    /// its shorter twin for a provider with no command to run.
    private static func withCommand(_ descriptor: ProviderDescriptor, _ loginCommand: String, _ key: String, _ keyWithout: String) -> String {
        let command = loginCommand.trimmingCharacters(in: .whitespaces)
        guard !command.isEmpty else {
            return String(format: Bundle.main.localizedString(forKey: keyWithout, value: nil, table: nil),
                          descriptor.displayName)
        }
        return String(format: Bundle.main.localizedString(forKey: key, value: nil, table: nil),
                      descriptor.displayName, command)
    }
}

/// The notice's layout, the same for every provider: the error and its two
/// buttons, then the limit and the missing-window lines.
private struct ProviderNoticeContent: View {
    let errorMessage: String?
    let showsLimitReached: Bool
    let showsNoWindows: Bool
    let isLoading: Bool
    let retry: () -> Void

    var body: some View {
        if errorMessage != nil || showsLimitReached || showsNoWindows {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                if let errorMessage {
                    HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.xs) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text(errorMessage)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(DS.Typography.label)
                    .foregroundStyle(.orange)
                    HStack(spacing: DS.Spacing.xs) {
                        retryButton
                        CopyDiagnosticButton()
                    }
                }
                if showsLimitReached {
                    Label(String(localized: "codex.limitReached"), systemImage: "exclamationmark.circle.fill")
                        .font(DS.Typography.label)
                        .foregroundStyle(.red)
                }
                if showsNoWindows {
                    Text("codex.test.noWindows")
                        .font(DS.Typography.label)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The way out, in front of the report meant for support: read the login
    /// again and try, like the popover's banner.
    private var retryButton: some View {
        Button(action: retry) {
            Text(String(localized: "error.banner.retry.button"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.orange.opacity(0.3))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
    }
}
