import Foundation

/// The prompt the guided screen hands to the user's coding agent (Claude
/// Code, Codex, Cursor...): find where a tool keeps its usage on this Mac,
/// write a script that turns it into a custom source file, schedule it, and
/// check it works.
///
/// In English whatever the app's language: agents follow English
/// instructions best, and the screen around it is localized. The template
/// is plain text with `{{PLACEHOLDERS}}` the app fills (`render`); the tests
/// hold that none survives, that the example JSON in it decodes with the
/// app's own decoder, and that the plist in it parses.
///
/// Paths are absolute on purpose: launchd does not expand `~`.
enum CustomSourcePrompt {

    struct Inputs: Equatable, Sendable {
        var name: String
        var slug: String
        var kind: CustomSourceKind
        var note: String
        var paths: CustomSourcePaths

        init(name: String, slug: String, kind: CustomSourceKind, note: String = "", paths: CustomSourcePaths = CustomSourcePaths()) {
            self.name = name
            self.slug = slug
            self.kind = kind
            self.note = note
            self.paths = paths
        }

        init(record: CustomSourceRecord, paths: CustomSourcePaths = CustomSourcePaths()) {
            self.init(name: record.displayName, slug: record.slug, kind: record.kind, note: record.note, paths: paths)
        }

        var file: URL { paths.file(for: slug) }
        var script: URL { paths.scripts.appendingPathComponent(slug + ".sh") }
        var log: URL { paths.logs.appendingPathComponent(slug + ".log") }
        var label: String { "dev.tokeneater.source.\(slug)" }
        var plist: URL {
            paths.home.appendingPathComponent("Library/LaunchAgents/\(label).plist")
        }
    }

    /// The prompt, every placeholder filled.
    static func render(_ inputs: Inputs) -> String {
        let name = inputs.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let values: [String: String] = [
            "NAME": name.isEmpty ? inputs.slug : name,
            "SLUG": inputs.slug,
            "FILE": inputs.file.path,
            "FOLDER": inputs.paths.sources.path,
            "SCRIPT": inputs.script.path,
            "SCRIPTS": inputs.paths.scripts.path,
            "LOG": inputs.log.path,
            "LOGS": inputs.paths.logs.path,
            "LABEL": inputs.label,
            "PLIST": inputs.plist.path,
            "KIND_HINT": kindHint(inputs.kind),
            "NOTE": noteBlock(inputs.note),
            "EXAMPLE": example,
        ]
        var out = template
        // Two passes: KIND_HINT and NOTE carry placeholders of their own.
        for _ in 0..<2 {
            for (key, value) in values {
                out = out.replacingOccurrences(of: "{{\(key)}}", with: value)
            }
        }
        return out
    }

    /// The example file the prompt shows. Kept valid by the tests.
    static let example = """
    {
      "version": 1,
      "updatedAt": "2026-12-17T10:00:00Z",
      "plan": "Pro",
      "refreshSeconds": 300,
      "windows": [
        {
          "id": "monthly",
          "label": "Credits",
          "percent": 62.5,
          "resetsAt": "2027-01-01T00:00:00Z",
          "windowSeconds": 2592000
        },
        {
          "id": "fast-model",
          "label": "Fast model",
          "used": 180,
          "limit": 500,
          "resetsAt": "2026-12-22T00:00:00Z",
          "windowSeconds": 604800
        }
      ],
      "balance": { "label": "Top-up left", "value": 12.5, "unit": "$" }
    }
    """

    // MARK: - Pieces

    static func kindHint(_ kind: CustomSourceKind) -> String {
        switch kind {
        case .cli:
            return """
            {{NAME}} is a command-line tool, so start with its own commands: `--help`, and subcommands such as `usage`, `status`, `quota`, `limits` or `billing`, ideally with a JSON output flag (`--json`, `--format json`). Also look at what it stores locally: the tool often caches the numbers it shows.
            """
        case .website:
            return """
            I usually check {{NAME}}'s usage on its website. Web pages change without notice, so first look for something sturdier that has the same numbers: an official CLI, a documented API, or a local file the desktop app or CLI keeps. Only if none exists, explain the options to me before touching any browser data.
            """
        case .api:
            return """
            {{NAME}} has an API and I have a key for it. Find the official endpoint that reports usage, quota or credits (check the API reference for words like usage, limits, quota, balance, billing). Read the key from where it already lives: the tool's own config file or the macOS Keychain. If it only exists as an environment variable in my shell profile, launchd won't see it: ask me to store it once with `security add-generic-password -s tokeneater-{{SLUG}} -a "$USER" -w` (macOS prompts me for the value) and read it in the script with `security find-generic-password -s tokeneater-{{SLUG}} -w`.
            """
        case .other:
            return """
            I'm not sure how {{NAME}} exposes its usage. Look at everything it installed on this Mac (CLI, app bundle, config and cache folders, logs) and at its official docs, then tell me the options you found before you pick one.
            """
        }
    }

    private static func noteBlock(_ note: String) -> String {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return "\nA note from me about {{NAME}}: \(trimmed)\n"
    }

    // MARK: - Template

    static let template = """
    I want TokenEater (the macOS menu bar app that tracks my AI usage limits) to show my {{NAME}} usage. TokenEater can't measure {{NAME}} itself: it reads one small JSON file that a script of mine keeps up to date. Please build that script, schedule it, and check it works.

    ## 1. Find the source of truth first

    Before writing any code, find where {{NAME}} exposes its usage on this Mac, then tell me in two or three lines what you found and what you plan to read.

    {{KIND_HINT}}
    {{NOTE}}
    Prefer, in this order:
    1. An official CLI command that prints usage, quota or credits, best with JSON output.
    2. A local file the tool keeps up to date itself (look under `~/.config`, `~/Library/Application Support`, `~/Library/Caches` and `~/.<tool>`).
    3. An official API that returns usage, called with a key or token I already have.

    Ground rules:
    - Read-only. Never change my account, settings or plan, and never spend credits or make paid calls just to measure.
    - Never ask me for a password. Never put a token, key or cookie in the JSON file, the script or the log. When a secret is needed, read it at run time from the tool's own config or the macOS Keychain.
    - Don't read my browser's cookies or scrape a logged-in web page unless I explicitly say yes after you've explained why nothing better exists.
    - If you can't find a reliable source, stop and tell me what you tried. Never guess or hardcode numbers.

    ## 2. Write this file

    Path: `{{FILE}}`
    (TokenEater watches `{{FOLDER}}` and picks changes up within seconds. Create the folder if it's missing.)

    Format, UTF-8 JSON:

    ```json
    {{EXAMPLE}}
    ```

    Fields:
    - `version`: always `1`.
    - `updatedAt` (required): when the script measured, ISO 8601 in UTC with a `Z` (`2026-12-17T10:00:00Z`), or Unix seconds. Write the time of the run, even when the numbers didn't change.
    - `windows`: one entry per limit, in the order I'd want to see them.
      - `id`: short, stable across runs, never translated (`monthly`, `gpt-5`, `daily-requests`).
      - `label`: what I'll read in the menu bar, 1 to 3 words (`Credits`, `GPT-5`).
      - `percent`: how much is USED, from 0 to 100. Not how much is left: if the tool reports what remains, write `100 - remaining%`.
      - or, instead of `percent`, `used` and `limit` as raw numbers in the same unit; TokenEater does the math.
      - `resetsAt` (optional): when this limit resets, same date format. Leave it out if it never resets.
      - `windowSeconds` (optional, but add it whenever you know it): the length of the period, `18000` for 5 hours, `86400` for a day, `604800` for a week, `2592000` for a 30-day month. With `resetsAt` it lets TokenEater tell me whether I'm burning faster than the period allows.
    - `plan` (optional): the plan name as the tool shows it.
    - `balance` (optional): an amount with no reset and no cap, such as prepaid credits: `{ "label": "Credits left", "value": 12.5, "unit": "$" }`.
    - `refreshSeconds` (optional): how often your job runs, so TokenEater knows when the numbers are late.
    - `error` (optional): when the script couldn't measure, one short sentence I can act on, such as `"Not logged in: run amp login"`. Keep `updatedAt` current and leave `windows` out, so old numbers never pass for fresh ones.

    Cases to handle:
    - Several limits (per model, per feature, a daily and a monthly cap): one window each, each with its own `id`.
    - A monthly quota: `windowSeconds` `2592000` and `resetsAt` at the start of the next billing cycle.
    - Credits with no limit and no reset: only `balance`, no `windows`.
    - Over the limit (overage): cap `percent` at `100`.
    - The tool not installed, logged out, offline or rate limited: write `error` (with `updatedAt`) and exit 0, never a crash or an empty file.
    - Unknown fields are ignored, so you can add your own for debugging.

    ## 3. The script

    - Save it as `{{SCRIPT}}` (create `{{SCRIPTS}}`). zsh is fine; use another language only if it's clearly simpler, and adjust the plist below.
    - Use only what's already installed on this Mac. Check with `command -v` before relying on `jq`, `python3` or anything else, and don't install new dependencies without asking me.
    - launchd runs with a minimal `PATH` (`/usr/bin:/bin:/usr/sbin:/sbin`) and without my shell profile: call tools by their absolute path, or set `PATH` at the top of the script.
    - Write atomically: build the JSON in `{{FILE}}.tmp`, then `mv` it over `{{FILE}}`. Never leave a half-written file behind.
    - Finish within 30 seconds: put a timeout on every network call (`curl --max-time 20`).
    - Log one line per run to stdout (what was measured, or the error), never a secret.

    ## 4. Schedule it

    Create `{{PLIST}}`:

    ```xml
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
        <key>Label</key>
        <string>{{LABEL}}</string>
        <key>ProgramArguments</key>
        <array>
            <string>/bin/zsh</string>
            <string>{{SCRIPT}}</string>
        </array>
        <key>StartInterval</key>
        <integer>300</integer>
        <key>RunAtLoad</key>
        <true/>
        <key>StandardOutPath</key>
        <string>{{LOG}}</string>
        <key>StandardErrorPath</key>
        <string>{{LOG}}</string>
    </dict>
    </plist>
    ```

    Keep 300 seconds unless the source is rate limited or slow to answer; never go below 60. Create `{{LOGS}}` before loading it.

    ## 5. Verify, then hand back to me

    1. Run `{{SCRIPT}}` once by hand, then `cat {{FILE}}` and check it against the format above (with `plutil -lint {{FILE}}` or `python3 -m json.tool`, whichever exists).
    2. `plutil -lint {{PLIST}}`
    3. `launchctl bootout gui/$(id -u)/{{LABEL}} 2>/dev/null; launchctl bootstrap gui/$(id -u) {{PLIST}}`
    4. `launchctl print gui/$(id -u)/{{LABEL}} | grep -E "state|last exit code"`, then `tail {{LOG}}`.
    5. Tell me what the script reads and how often, then ask me to look at TokenEater: its "Add your own source" screen ticks each check as soon as the file is right, and says exactly which field to fix if it isn't.

    To remove it later: `launchctl bootout gui/$(id -u)/{{LABEL}}`, then delete `{{PLIST}}`, `{{SCRIPT}}` and `{{FILE}}`.
    """
}
