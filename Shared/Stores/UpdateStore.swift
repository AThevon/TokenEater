import Foundation
import AppKit

@MainActor
final class UpdateStore: ObservableObject {
    @Published var updateState: UpdateState = .idle
    @Published var brewMigrationState: BrewMigrationState = .notNeeded
    @Published var brewUninstallCommand: String = ""

    /// Release notes fetched from the GitHub API for the `.available` version.
    /// `nil` while the fetch is pending or if it failed (UI shows a fallback in
    /// that case). Cleared when the modal dismisses.
    @Published var releaseNotes: String?
    @Published var releaseNotesLoading: Bool = false

    private let service: UpdateServiceProtocol
    private let brewMigration: BrewMigrationServiceProtocol
    private let signatureVerifier: SignatureVerifierProtocol
    private let publicKeyProvider: () -> String?
    private let bundleURLProvider: () -> URL

    private var migrationDismissed: Bool {
        get { UserDefaults.standard.bool(forKey: "brewMigrationDismissed") }
        set { UserDefaults.standard.set(newValue, forKey: "brewMigrationDismissed") }
    }

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    init(
        service: UpdateServiceProtocol = UpdateService(),
        brewMigration: BrewMigrationServiceProtocol = BrewMigrationService(),
        signatureVerifier: SignatureVerifierProtocol = SignatureVerifier(),
        publicKeyProvider: @escaping () -> String? = UpdateStore.bundledPublicKey,
        bundleURLProvider: @escaping () -> URL = { Bundle.main.bundleURL }
    ) {
        self.service = service
        self.brewMigration = brewMigration
        self.signatureVerifier = signatureVerifier
        self.publicKeyProvider = publicKeyProvider
        self.bundleURLProvider = bundleURLProvider
        self.brewUninstallCommand = brewMigration.brewUninstallCommand()
    }

    static func bundledPublicKey() -> String? {
        guard let url = Bundle.main.url(forResource: "SparklePublicKey", withExtension: "txt"),
              let contents = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        return contents.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Update Flow

    func checkForUpdates() {
        guard !updateState.isModalVisible else { return }
        updateState = .checking
        Task {
            do {
                if let item = try await service.checkForUpdate() {
                    updateState = .available(
                        version: item.version,
                        downloadURL: item.downloadURL,
                        signature: item.edSignature,
                        expectedLength: item.expectedLength
                    )
                    loadReleaseNotes(for: item.version)
                } else {
                    updateState = .upToDate
                    try? await Task.sleep(for: .seconds(3))
                    if case .upToDate = updateState { updateState = .idle }
                }
            } catch {
                updateState = .error(error.localizedDescription)
                try? await Task.sleep(for: .seconds(5))
                if case .error = updateState { updateState = .idle }
            }
        }
    }

    /// Starts over from the check after any failure: the download link may
    /// have changed, and a check that failed has nothing to download yet.
    func retryAfterError() {
        updateState = .idle
        checkForUpdates()
    }

    /// Kick off a background fetch of the GitHub release notes for a version.
    /// The fetch is best-effort: on failure, `releaseNotes` stays `nil` and the
    /// modal shows a "View on GitHub" link instead of the rendered notes.
    private func loadReleaseNotes(for version: String) {
        releaseNotes = nil
        releaseNotesLoading = true
        Task {
            let notes = await service.fetchReleaseNotes(version: version)
            await MainActor.run {
                self.releaseNotes = notes
                self.releaseNotesLoading = false
            }
        }
    }

    func downloadUpdate() {
        guard case .available(_, let url, let signature, let expectedLength) = updateState else { return }
        updateState = .downloading(progress: 0)
        Task {
            do {
                let fileURL = try await service.downloadUpdate(from: url) { [weak self] progress in
                    Task { @MainActor in
                        guard let self else { return }
                        if case .downloading = self.updateState {
                            self.updateState = .downloading(progress: progress)
                        }
                    }
                }
                updateState = .downloaded(
                    fileURL: fileURL,
                    signature: signature,
                    expectedLength: expectedLength
                )
            } catch {
                updateState = .error(error.localizedDescription)
            }
        }
    }

    /// Whether the in-app installer may run from where this bundle currently sits.
    ///
    /// The install script is bundled inside the installer applet, and it only
    /// stays out of reach while the app bundle itself cannot be written to. macOS
    /// only guarantees that for a notarized bundle at the top level of
    /// /Applications, which is where both the installer and the Homebrew cask put
    /// it. Anywhere else (~/Applications, a subdirectory of /Applications, a local
    /// build, a translocated copy) a process running as the user can swap the
    /// script before the privileged step reads it, which is exactly the race this
    /// path was hardened against. The code signature seal does not help here:
    /// tampering invalidates it, but macOS still launches the applet and runs the
    /// modified script.
    var isInAppUpdateSupported: Bool {
        bundleURLProvider().resolvingSymlinksInPath()
            .deletingLastPathComponent().path == "/Applications"
    }

    func installUpdate() {
        guard case .downloaded(let dmgURL, let signature, let expectedLength) = updateState else { return }

        // Fail closed rather than escalate from a bundle we cannot vouch for.
        guard isInAppUpdateSupported else {
            updateState = .error(String(localized: "update.error.notInApplications"))
            return
        }

        // Fail-closed: verify length + signature BEFORE giving the DMG to the privileged installer.
        if let verificationError = verifyDownloadedUpdate(
            at: dmgURL,
            signature: signature,
            expectedLength: expectedLength
        ) {
            updateState = .error(verificationError)
            return
        }

        updateState = .installing

        let realHome: String = {
            guard let pw = getpwuid(getuid()) else { return NSHomeDirectory() }
            return String(cString: pw.pointee.pw_dir)
        }()

        let sharedDir = "\(realHome)/Library/Application Support/com.tokeneater.shared"
        let dmgSharedPath = "\(sharedDir)/TokenEater.dmg"

        // Copy DMG from sandbox container to shared dir (root can't access containers)
        do {
            try? FileManager.default.removeItem(atPath: dmgSharedPath)
            try FileManager.default.copyItem(atPath: dmgURL.path, toPath: dmgSharedPath)
        } catch {
            updateState = .error(error.localizedDescription)
            return
        }

        // Launch pre-built installer .app from our Resources (no quarantine)
        guard let installerURL = Bundle.main.url(
            forResource: "TokenEaterInstaller",
            withExtension: "app"
        ) else {
            updateState = .error("Installer not found in bundle")
            return
        }

        let openProcess = Process()
        openProcess.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        openProcess.arguments = [installerURL.path]
        do {
            try openProcess.run()
        } catch {
            updateState = .error(error.localizedDescription)
            return
        }

        // 3. Quit - installer waits for us, then shows admin dialog and installs
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            NSApp.terminate(nil)
        }
    }

    func dismissUpdateModal() {
        updateState = .idle
        releaseNotes = nil
        releaseNotesLoading = false
    }

    // MARK: - Verification

    /// Returns a localized error message if verification fails, or nil if the DMG is acceptable.
    /// Size check is only enforced when the appcast advertises a positive expected length
    /// (older appcast entries sometimes ship `length="0"`, which we treat as "unknown").
    /// Signature verification is always required (fail-closed).
    func verifyDownloadedUpdate(
        at dmgURL: URL,
        signature: String?,
        expectedLength: Int64?
    ) -> String? {
        if let expected = expectedLength, expected > 0 {
            let actual = (try? FileManager.default.attributesOfItem(atPath: dmgURL.path)[.size] as? Int64) ?? -1
            if actual != expected {
                return String(localized: "update.error.sizeMismatch")
            }
        }

        guard let signature, !signature.isEmpty else {
            return String(localized: "update.error.signatureMissing")
        }

        guard let publicKey = publicKeyProvider(), !publicKey.isEmpty else {
            return String(localized: "update.error.verifyReadFailed")
        }

        guard let dmgData = try? Data(contentsOf: dmgURL) else {
            return String(localized: "update.error.verifyReadFailed")
        }

        guard signatureVerifier.verify(
            data: dmgData,
            base64Signature: signature,
            base64PublicKey: publicKey
        ) else {
            return String(localized: "update.error.signatureInvalid")
        }

        return nil
    }

    // MARK: - Brew Migration

    func checkBrewMigration() {
        if migrationDismissed {
            brewMigrationState = .dismissed
        } else if brewMigration.isBrewInstall() {
            brewMigrationState = .detected
        } else {
            brewMigrationState = .notNeeded
        }
    }

    func dismissBrewMigration() {
        migrationDismissed = true
        brewMigrationState = .dismissed
    }
}
