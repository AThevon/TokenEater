import Foundation
import Testing

/// The prompt is what most users will ever see of the format, through their
/// agent: it has to be complete, consistent with the decoder, and runnable.
@Suite("Custom source prompt")
struct CustomSourcePromptTests {

    private static let paths = CustomSourcePaths(home: URL(fileURLWithPath: "/Users/someone", isDirectory: true))

    private func render(_ kind: CustomSourceKind = .cli, note: String = "") -> String {
        CustomSourcePrompt.render(.init(name: "Meta Muse", slug: "meta-muse", kind: kind, note: note, paths: Self.paths))
    }

    /// The fenced blocks of a language, in order.
    private func blocks(_ language: String, in text: String) -> [String] {
        let parts = text.components(separatedBy: "```\(language)\n")
        return parts.dropFirst().compactMap { $0.components(separatedBy: "\n```").first }
    }

    @Test("every placeholder is filled, for every kind, with and without a note")
    func placeholdersFilled() {
        for kind in CustomSourceKind.allCases {
            for note in ["", "The usage page is at example.com/usage"] {
                let prompt = render(kind, note: note)
                #expect(!prompt.contains("{{"), "\(kind): a placeholder survived")
                #expect(!prompt.contains("}}"))
            }
        }
    }

    @Test("it names the tool, the exact file, the script, the log and the LaunchAgent, with absolute paths")
    func namesEverything() {
        let prompt = render()
        #expect(prompt.contains("Meta Muse"))
        #expect(prompt.contains("/Users/someone/.tokeneater/sources/meta-muse.json"))
        #expect(prompt.contains("/Users/someone/.tokeneater/scripts/meta-muse.sh"))
        #expect(prompt.contains("/Users/someone/.tokeneater/logs/meta-muse.log"))
        #expect(prompt.contains("/Users/someone/Library/LaunchAgents/dev.tokeneater.source.meta-muse.plist"))
        #expect(prompt.contains("launchctl bootstrap gui/$(id -u)"))
        #expect(prompt.contains("plutil -lint"))
        #expect(!prompt.contains("~/.tokeneater/sources/meta-muse"), "launchd does not expand ~")
    }

    @Test("the kind tunes where the agent looks first, and the note reaches it")
    func kindAndNote() {
        let hints = CustomSourceKind.allCases.map { CustomSourcePrompt.kindHint($0) }
        #expect(Set(hints).count == hints.count)
        #expect(render(.api).contains("security add-generic-password -s tokeneater-meta-muse"))
        #expect(render(.website).contains("browser"))
        #expect(render(note: "I'm on the Team plan").contains("I'm on the Team plan"))
        #expect(!render(note: "  ").contains("A note from me"))
    }

    @Test("the ground rules are there: read-only, no secret in the file, no cookies without asking, no guessing")
    func groundRules() {
        let prompt = render()
        #expect(prompt.contains("Read-only"))
        #expect(prompt.contains("Never ask me for a password"))
        #expect(prompt.contains("Keychain"))
        #expect(prompt.contains("cookies"))
        #expect(prompt.contains("Never guess"))
        #expect(prompt.contains("atomically"))
        #expect(prompt.contains("`error`"))
    }

    @Test("the example JSON in the prompt is a valid file for the app's own decoder")
    func exampleDecodes() throws {
        let examples = blocks("json", in: render())
        #expect(examples.count == 1)
        let example = try #require(examples.first)
        let document = try #require(CustomSourceDecoder.decode(Data(example.utf8)).document)
        #expect(document.windows.count == 2)
        #expect(document.windows.contains { $0.windowSeconds != nil && $0.resetsAt != nil })
        #expect(document.balance != nil)
        #expect(document.refreshSeconds == 300)
        #expect(CustomSourceDecoder.decode(Data(CustomSourcePrompt.example.utf8)).document == document)
    }

    @Test("every field the decoder reads is explained in the prompt")
    func fieldsExplained() {
        let prompt = render()
        for field in ["version", "updatedAt", "windows", "id", "label", "percent", "used", "limit",
                      "resetsAt", "windowSeconds", "plan", "balance", "refreshSeconds", "error"] {
            #expect(prompt.contains("`\(field)`"), "\(field) is not explained")
        }
    }

    @Test("the LaunchAgent in the prompt is a valid plist with the label, the interval and RunAtLoad")
    func plistParses() throws {
        let xml = try #require(blocks("xml", in: render()).first)
        let plist = try PropertyListSerialization.propertyList(from: Data(xml.utf8), format: nil)
        let dict = try #require(plist as? [String: Any])
        #expect(dict["Label"] as? String == "dev.tokeneater.source.meta-muse")
        #expect(dict["StartInterval"] as? Int == 300)
        #expect(dict["RunAtLoad"] as? Bool == true)
        #expect((dict["ProgramArguments"] as? [String])?.last == "/Users/someone/.tokeneater/scripts/meta-muse.sh")
        #expect(dict["StandardOutPath"] as? String == "/Users/someone/.tokeneater/logs/meta-muse.log")
    }

    @Test("no em dash, and plain ASCII apart from the tool's name")
    func typography() {
        let prompt = render()
        #expect(!prompt.contains("\u{2014}"))
        #expect(prompt.unicodeScalars.allSatisfy { $0.isASCII })
    }

    @Test("the record carries what the prompt needs")
    func fromRecord() {
        let record = CustomSourceRecord(id: CustomSourceRecord.newID(), slug: "amp", name: "Amp", kind: .api, note: "hi")
        let inputs = CustomSourcePrompt.Inputs(record: record, paths: Self.paths)
        #expect(inputs.name == "Amp")
        #expect(inputs.kind == .api)
        #expect(inputs.label == record.launchdLabel)
    }
}
