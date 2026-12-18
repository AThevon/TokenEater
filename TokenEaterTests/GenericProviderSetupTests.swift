import Foundation
import Testing

/// Settings > Providers and the onboarding wizard with a provider that is
/// neither Claude nor Codex: `FakeProviderTests.fake`, registered in a
/// registry bound to each test. Claude and Codex keep their own suites
/// (`OnboardingViewModelTests`), untouched.
@Suite("Setup of a provider added after Codex", .serialized)
@MainActor
struct GenericProviderSetupTests {

    private static let fake = FakeProviderTests.fake
    private static let fakeID = FakeProviderTests.fakeID

    private static let keys = [
        "overlayEnabled", "hasCompletedOnboarding", "claudeEnabled", "codexEnabled",
        "activeProviderMode", "popoverComposition", "menuBarComposition", "sectionOrder",
        SettingsStore.codexSeededInAllKey,
        "provider.fake-monthly.enabled", "provider.fake-monthly.seededInAllMode",
    ]

    /// Clean before each test, never after (the suite convention).
    private func clean() {
        for key in Self.keys { UserDefaults.standard.removeObject(forKey: key) }
    }

    private func withFake<R>(_ body: () throws -> R) rethrows -> R {
        try ProviderRegistry.$current.withValue(ProviderRegistry(registering: [Self.fake]), operation: body)
    }

    private func makeViewModel(
        fakeState: @escaping () -> ProviderAuthState?
    ) -> OnboardingViewModel {
        OnboardingViewModel(
            tokenProvider: MockTokenProvider(),
            repository: MockUsageRepository(),
            notificationService: MockNotificationService(),
            codexAuthStateProvider: { .notInstalled },
            providerAuthReader: { id in id == Self.fakeID ? fakeState() : nil }
        )
    }

    private static let signedIn = ProviderAuthState.signedIn(
        accountID: nil, planType: "pro", expiresAt: Date().addingTimeInterval(86_400)
    )

    // MARK: - Onboarding

    @Test("the wizard lists the fake after Claude and Codex, in one row of three; Copilot waits for its login")
    func listedInTheWizard() {
        clean()
        withFake {
            #expect(ProviderRegistry.ids == [.claude, .codex, .copilot, .gemini, Self.fakeID])
            // GitHub Copilot and Gemini, offered on detection, have no login here.
            let vm = makeViewModel(fakeState: { .notInstalled })
            #expect(vm.offeredProviders == [.claude, .codex, Self.fakeID])
            #expect(OnboardingViewModel.setupRows(vm.offeredProviders) == [[.claude, .codex, Self.fakeID]])
        }
        // Today's two stay side by side, four go two by two.
        #expect(OnboardingViewModel.setupRows([.claude, .codex]) == [[.claude, .codex]])
        let four = [ProviderID.claude, .codex, Self.fakeID, ProviderID(rawValue: "other")!]
        #expect(OnboardingViewModel.setupRows(four).map(\.count) == [2, 2])
        let five = four + [ProviderID(rawValue: "fifth")!]
        #expect(OnboardingViewModel.setupRows(five).map(\.count) == [3, 2])
    }

    @Test("detected: the source's silent answer gives the same five states, never Codex's")
    func detectedStates() {
        clean()
        withFake {
            var state: ProviderAuthState? = .notInstalled
            let vm = makeViewModel(fakeState: { state })
            #expect(vm.setupState(for: Self.fakeID) == .notInstalled)

            state = .noCredentials
            vm.checkProvider(Self.fakeID)
            #expect(vm.setupState(for: Self.fakeID) == .needsAction)

            state = .untrackableLogin(kind: "apiKey")
            vm.checkProvider(Self.fakeID)
            #expect(vm.setupState(for: Self.fakeID) == .needsAction)

            state = Self.signedIn
            vm.checkProvider(Self.fakeID)
            #expect(vm.setupState(for: Self.fakeID) == .ready)

            // Expired is still signed in; it must not read as ready.
            state = .signedIn(accountID: nil, planType: nil, expiresAt: .distantPast)
            vm.checkProvider(Self.fakeID)
            if case .failed = vm.setupState(for: Self.fakeID) {} else {
                Issue.record("an expired login must report a failed state")
            }

            // A provider with no store to ask is not installed, not checking forever.
            state = nil
            vm.checkProvider(Self.fakeID)
            #expect(vm.setupState(for: Self.fakeID) == .notInstalled)
        }
    }

    @Test("not installed and off: neither a step nor a way to finish")
    func notInstalled() {
        clean()
        withFake {
            let vm = makeViewModel(fakeState: { .notInstalled })
            vm.claudeCodeStatus = .notFound
            #expect(!vm.isTracked(Self.fakeID))
            #expect(vm.totalSteps == 1)
            #expect(!vm.canFinish)
            vm.trackedProviders = [Self.fakeID]
            #expect(vm.totalSteps == 2)
            #expect(vm.readyCount == 0)
            #expect(!vm.canFinish)
        }
    }

    @Test("a working login on the fake alone is enough to finish")
    func finishWithOnlyTheFake() {
        clean()
        withFake {
            let vm = makeViewModel(fakeState: { Self.signedIn })
            vm.claudeCodeStatus = .notFound
            vm.claudeEnabled = false
            vm.codexEnabled = false
            #expect(!vm.canFinish)
            vm.trackedProviders = [Self.fakeID]
            #expect(vm.isReady(Self.fakeID))
            #expect(vm.totalSteps == 1)
            #expect(vm.readyCount == 1)
            #expect(vm.canFinish)
            #expect(vm.finishIsProminent)
        }
    }

    @Test("its switch is mirrored from the store like Claude's and Codex's")
    func switchMirrored() {
        clean()
        withFake {
            let store = SettingsStore(
                notificationService: MockNotificationService(),
                tokenProvider: MockTokenProvider(),
                sharedFileService: MockSharedFileService(),
                codexAuthStateProvider: { .notInstalled }
            )
            let vm = makeViewModel(fakeState: { Self.signedIn })
            #expect(vm.trackedProviders.isEmpty)
            store.setProviderEnabled(Self.fakeID, true)
            vm.syncTracking(from: store)
            #expect(vm.trackedProviders == [Self.fakeID])
            #expect(vm.readyCount >= 1)
            store.setProviderEnabled(Self.fakeID, false)
            vm.syncTracking(from: store)
            #expect(vm.trackedProviders.isEmpty)
        }
    }

    @Test("the reader is read through the provider's own store, silently")
    func readsThroughTheStore() {
        clean()
        let source = MockUsageSource(descriptor: Self.fake)
        source.stubbedAuthState = .noCredentials
        let store = ProviderUsageStore(source: source, notificationService: MockNotificationService())
        #expect(store.detectAuthState() == .noCredentials)
        source.stubbedAuthState = Self.signedIn
        #expect(store.detectAuthState() == Self.signedIn)
        #expect(store.auth == Self.signedIn)
        // Detection drops no cached login.
        #expect(source.invalidateCount == 0)
    }

    // MARK: - Settings card wording

    @Test("the card's summary: one state per login, facts only once signed in")
    func connectionSummary() {
        withFake {
            let notInstalled = ProviderConnectionSummary(descriptor: Self.fake, auth: .notInstalled)
            #expect(notInstalled.state == .notInstalled)
            #expect(!notInstalled.needsLogin)
            #expect(notInstalled.facts.isEmpty)

            let signedOut = ProviderConnectionSummary(descriptor: Self.fake, auth: .noCredentials)
            #expect(signedOut.state == .signedOut && signedOut.needsLogin)

            let untrackable = ProviderConnectionSummary(descriptor: Self.fake, auth: .untrackableLogin(kind: "apiKey"))
            #expect(untrackable.state == .untrackable && untrackable.needsLogin)

            let signedIn = ProviderConnectionSummary(descriptor: Self.fake, auth: Self.signedIn)
            #expect(signedIn.state == .signedIn && !signedIn.needsLogin)
            #expect(signedIn.facts.count == 2)
            #expect(signedIn.facts.first == "Pro")
            #expect(signedIn.statusLine.components(separatedBy: " · ").count == 3)

            // The payload's plan wins over the login's claim.
            let team = ProviderConnectionSummary(descriptor: Self.fake, auth: Self.signedIn, plan: "TEAM")
            #expect(team.facts.first == "TEAM")

            // A refused call on a tracked provider reads as expired, like Codex.
            let refused = ProviderConnectionSummary(descriptor: Self.fake, auth: Self.signedIn, loginRefused: true)
            #expect(refused.state == .expired && refused.needsLogin && refused.facts.isEmpty)
            let expired = ProviderConnectionSummary(
                descriptor: Self.fake,
                auth: .signedIn(accountID: nil, planType: nil, expiresAt: .distantPast)
            )
            #expect(expired.state == .expired)
        }
        #expect(ProviderConnectionSummary.planLabel(nil) == nil)
        #expect(ProviderConnectionSummary.planLabel("  ") == nil)
        #expect(ProviderConnectionSummary.planLabel("pro") == "Pro")
        #expect(ProviderConnectionSummary.planLabel("Business") == "Business")
    }
}
