import Testing
import Foundation

/// The jump from a watcher card to a session's panel in VS Code and its
/// forks, through the Claude Code extension's URI handler (#301).
@Suite("Editor session links")
struct EditorSessionLinkTests {

    private static let sessionId = "aab8ad29-0efe-4450-a838-8478e89bfec2"
    private static let cursor = "com.todesktop.230313mzl4w4u92"

    private func launch(_ entrypoint: String?, sessionId: String = Self.sessionId) -> SessionLaunch {
        SessionLaunch(sessionId: sessionId, entrypoint: entrypoint)
    }

    // MARK: - Scheme table

    @Test("each VS Code-family editor maps to its own scheme")
    func schemeTable() {
        #expect(ProcessResolver.editorURLSchemes == [
            "com.microsoft.VSCode": "vscode",
            "com.microsoft.VSCodeInsiders": "vscode-insiders",
            "com.todesktop.230313mzl4w4u92": "cursor",
            "com.exafunction.windsurf": "windsurf",
            "com.vscodium": "vscodium",
        ])
    }

    @Test("terminals and other editors have no scheme")
    func noSchemeForTerminals() {
        for bundle in ["com.apple.Terminal", "com.googlecode.iterm2", "net.kovidgoyal.kitty", "dev.zed.Zed"] {
            #expect(ProcessResolver.editorURLSchemes[bundle] == nil)
        }
    }

    // MARK: - URL building

    @Test("builds the extension's open link")
    func buildsLink() {
        let url = ProcessResolver.editorSessionURL(scheme: "vscode", sessionId: Self.sessionId)
        #expect(url?.absoluteString == "vscode://anthropic.claude-code/open?session=\(Self.sessionId)")
    }

    @Test("keeps an uppercase uuid as is")
    func uppercaseUUID() {
        let id = Self.sessionId.uppercased()
        let url = ProcessResolver.editorSessionURL(scheme: "cursor", sessionId: id)
        #expect(url?.absoluteString == "cursor://anthropic.claude-code/open?session=\(id)")
    }

    @Test(
        "refuses anything but a uuid-shaped session id",
        arguments: [
            "",
            "not-a-session",
            "aab8ad29-0efe-4450-a838-8478e89bfec2&x=1",
            "aab8ad29-0efe-4450-a838-8478e89bfec2 ",
            "aab8ad29-0efe-4450-a838-8478e89bfeg2",
            "aab8ad29-0efe-4450-a838-8478e89bfec",
            "aab8ad290efe4450a8388478e89bfec2",
            "../../aab8ad29-0efe-4450-a838-8478e89b",
            "aab8ad29-0efe-4450-a838-8478e89bfec2\n",
            "aab8ad29-0efe-4450-a838-8478e89bfé2",
        ]
    )
    func rejectsBadIds(_ id: String) {
        #expect(ProcessResolver.editorSessionURL(scheme: "vscode", sessionId: id) == nil)
        #expect(!ProcessResolver.isSessionIdShaped(id))
    }

    @Test("the query holds only the encoded session id")
    func queryIsTheSessionOnly() throws {
        let url = try #require(ProcessResolver.editorSessionURL(scheme: "windsurf", sessionId: Self.sessionId))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "windsurf")
        #expect(components.host == "anthropic.claude-code")
        #expect(components.path == "/open")
        #expect(components.queryItems == [URLQueryItem(name: "session", value: Self.sessionId)])
    }

    // MARK: - Decision

    @Test("an extension session in Cursor opens a cursor:// link")
    func extensionSessionInCursor() {
        let url = ProcessResolver.editorSessionURL(
            hostBundleID: Self.cursor, launch: launch("claude-vscode"), hasTTY: false
        )
        #expect(url?.absoluteString == "cursor://anthropic.claude-code/open?session=\(Self.sessionId)")
    }

    @Test("each editor gets its own scheme for an extension session")
    func everyEditor() {
        for (bundle, scheme) in ProcessResolver.editorURLSchemes {
            let url = ProcessResolver.editorSessionURL(
                hostBundleID: bundle, launch: launch("claude-vscode"), hasTTY: false
            )
            #expect(url?.scheme == scheme)
        }
    }

    @Test("a terminal session keeps the terminal path")
    func terminalSession() {
        #expect(ProcessResolver.editorSessionURL(
            hostBundleID: "com.googlecode.iterm2", launch: launch("cli"), hasTTY: true
        ) == nil)
        #expect(ProcessResolver.editorSessionURL(
            hostBundleID: "com.apple.Terminal", launch: launch("claude-vscode"), hasTTY: false
        ) == nil)
    }

    @Test("a CLI session in the editor's integrated terminal is not reopened in a panel")
    func integratedTerminal() {
        #expect(ProcessResolver.editorSessionURL(
            hostBundleID: "com.microsoft.VSCode", launch: launch("cli"), hasTTY: true
        ) == nil)
        #expect(ProcessResolver.editorSessionURL(
            hostBundleID: "com.microsoft.VSCode", launch: launch("cli"), hasTTY: false
        ) == nil)
    }

    @Test("with no entrypoint, only a process without a terminal gets the link")
    func missingEntrypoint() {
        #expect(ProcessResolver.editorSessionURL(
            hostBundleID: "com.microsoft.VSCode", launch: launch(nil), hasTTY: false
        )?.scheme == "vscode")
        #expect(ProcessResolver.editorSessionURL(
            hostBundleID: "com.microsoft.VSCode", launch: launch(nil), hasTTY: true
        ) == nil)
    }

    @Test("no registry entry or a bad id keeps the plain activation")
    func noLaunchOrBadId() {
        #expect(ProcessResolver.editorSessionURL(
            hostBundleID: "com.microsoft.VSCode", launch: nil, hasTTY: false
        ) == nil)
        #expect(ProcessResolver.editorSessionURL(
            hostBundleID: "com.microsoft.VSCode",
            launch: launch("claude-vscode", sessionId: "x&session=evil"),
            hasTTY: false
        ) == nil)
    }
}
