import SwiftUI

/// The one place the dashboard admits that a provider is not answering.
///
/// It used to live inside the Codex section, which the composable dashboard
/// replaced. Blocks render numbers, so an expired token drew a hero at 0%
/// with a cheerful empty grid under it and said nothing at all. A state
/// banner is not a block either: it belongs to no layout, Studio cannot hide
/// it, and it renders above the blocks in every mode.
///
/// Symmetric across providers because the two stores expose the same
/// `AppErrorState`. The two Codex-only rows below it are genuinely
/// Codex-only: OpenAI reports its windows dynamically, so "connected but no
/// window" and "limit reached" are states Claude's fixed 5h/7d pair cannot
/// be in.
struct ProviderStatusNotice: View {
    let provider: MetricProvider

    @EnvironmentObject private var usageStore: UsageStore
    @EnvironmentObject private var codexStore: CodexUsageStore

    var body: some View {
        if hasContent {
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
        .disabled(provider == .claude ? usageStore.isLoading : codexStore.isLoading)
    }

    private func retry() {
        switch provider {
        case .claude:
            usageStore.handleTokenChange()
            Task { await usageStore.refresh(force: true) }
        case .codex:
            codexStore.handleAuthChange()
            Task { await codexStore.refresh(force: true) }
        // Nothing to retry for a provider with no store yet.
        default:
            break
        }
    }

    private var hasContent: Bool {
        errorMessage != nil || showsLimitReached || showsNoWindows
    }

    /// Nil while the provider is fine, and nil as well for the calm case
    /// where the token is momentarily unreadable but a snapshot is still on
    /// screen: the app recovers from that by itself, and an alarm the user
    /// cannot act on is worse than no alarm. An hour after the login expired
    /// it no longer recovers by itself, and the notice says what to do (#268).
    private var errorMessage: String? {
        switch provider {
        case .claude:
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
        case .codex:
            // Calm for the first hour, like Claude's; past it the numbers are
            // greyed and dated, and this says why.
            guard !codexStore.isAwaitingRefresh || codexStore.lastNumbersDate != nil else { return nil }
            switch codexStore.errorState {
            case .tokenUnavailable: return codexStore.connectionStatus
            case .rateLimited:      return String(localized: "codex.error.rateLimited")
            case .networkError:     return String(localized: "error.network.generic")
            case .none:             return nil
            }
        // No store reports errors for another provider yet.
        default:
            return nil
        }
    }

    private var showsLimitReached: Bool {
        provider == .codex && codexStore.limitReached
    }

    private var showsNoWindows: Bool {
        provider == .codex
            && codexStore.windows.isEmpty
            && !codexStore.hasError
            && !codexStore.isLoading
    }
}
