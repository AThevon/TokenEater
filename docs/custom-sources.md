# Custom sources

TokenEater reads Claude, Codex, GitHub Copilot and Gemini on its own. For any other tool with a usage limit (Amp credits, Cursor requests, an internal API, a prepaid balance), you can add **your own source**: a small script of yours writes the numbers to a JSON file, and TokenEater reads that file. The source then gets everything a built-in provider gets: menu bar segments, a popover section, a dashboard section, Smart Color, pacing, alerts and a widget.

The quickest way is the guided screen: **Settings > Providers > Add your own source**. Name the tool, copy the prompt it gives you into your coding agent (Claude Code, Codex, Cursor...), and the agent finds where the tool exposes its usage, writes the script, schedules it and checks it. The screen ticks each check as the file arrives and tells you exactly which field to fix if something is off.

This page is for doing it by hand, or for checking what the agent wrote.

## Where the file goes

```
~/.tokeneater/sources/<slug>.json
```

One file per source. The slug is shown in the guided screen (`amp` for "Amp", `my-team-api` for "My team API"). TokenEater creates the folder, watches it, and picks a change up within a second or so. It never writes into your file (except the sample it offers to create, on request, when no file exists yet) and never runs your script.

Write the file atomically: build it in `<slug>.json.tmp`, then `mv` it over `<slug>.json`. Besides never leaving a half-written file, a rename is what wakes the folder watcher at once; a file rewritten in place is still picked up, at the next regular refresh.

## The format (version 1)

```json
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
```

| Field | Required | What it is |
|-------|----------|------------|
| `version` | no (defaults to 1) | Always `1`. A higher number is refused with a clear message. |
| `updatedAt` | **yes** | When your script measured. ISO 8601 with a time zone (`2026-12-17T10:00:00Z`, `2026-12-17T11:00:00+01:00`, fractional seconds allowed) or Unix time in seconds (milliseconds are recognised too). A date with no time zone is refused, since it cannot be told apart from local time. |
| `windows` | see below | One entry per limit, in the order you want to see them. 20 at most. |
| `windows[].id` | no | Short and stable across runs (`monthly`, `gpt-5`). Layouts and alerts point at it, so never translate or renumber it. Derived from `label` when missing. |
| `windows[].label` | no | What you read in the menu bar, popover and dashboard, 1 to 3 words. Without it, the window is named by its length (`30d`). |
| `windows[].percent` | one of the two | How much is **used**, from 0 to 100. Not what is left. |
| `windows[].used` + `windows[].limit` | one of the two | Raw numbers in the same unit; TokenEater computes the percentage. `used` above `limit` (overage) reads as 100%. |
| `windows[].resetsAt` | no | When the limit resets. Leave it out for a limit that never resets: no countdown, no pacing. |
| `windows[].windowSeconds` | no, but valuable | The length of the period: `18000` (5 h), `86400` (a day), `604800` (a week), `2592000` (30 days). With `resetsAt` it enables pacing (are you burning faster than the period allows?) and picks the right alert words. Without it, TokenEater learns the length from two successive resets it sees. |
| `plan` | no | The plan name as the tool shows it. |
| `balance` | no | An amount with no reset and no cap, such as prepaid credits: `value` (number, required), `label`, `unit` (`$`, `€`, `credits`...). Shown as a pill under the source's gauges, and alone when there are no windows. |
| `refreshSeconds` | no | How often your script runs. Numbers older than twice that (10 minutes at least) are shown greyed and dated. Without it, the limit is one hour. |
| `error` | no | When your script could not measure: one short sentence you can act on (`"Not logged in: run amp login"`). TokenEater shows it in the popover, the dashboard and Settings. Keep `updatedAt` current and leave `windows` out, so old numbers never pass for fresh ones. |
| `name`, `icon` | no | `icon` is `"sf:<SF Symbol name>"` or `"file:<picture next to the json>"`, used while you kept the default letter in TokenEater. `name` is informative only: the name you typed in TokenEater wins. |

A file needs at least one window, a balance or an error. Unknown fields are ignored, so you can add your own for debugging. Numbers may be written as strings (`"85"`) and `null` reads as absent.

### Cases

- **Several limits** (per model, per feature, a daily and a monthly cap): one window each, each with its own `id`.
- **A monthly quota**: `windowSeconds: 2592000` and `resetsAt` at the start of the next billing cycle.
- **Credits with no limit**: only `balance`, no `windows`.
- **Only the remaining amount is known**: write `percent: 100 - remaining%`, or `used: limit - remaining` with `limit`.
- **The tool is not installed, logged out, offline or rate limited**: write `error` and exit 0.

## What TokenEater says about your file

The guided screen and Settings name the field and the value: `windows[0].percent is 120. It has to be between 0 and 100 (the share used).`, `updatedAt is “2026-12-17T10:00:00”, with no time zone. Add Z for UTC: 2026-12-17T10:00:00Z.`, `This isn't valid JSON (around line 4)...`. A broken file never affects the other providers: the source shows the problem and keeps its last good numbers, greyed once they are late. A day without an update adds a gentle notice on the dashboard.

## Scheduling it with launchd

A user LaunchAgent runs your script every five minutes, also right after login:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>dev.tokeneater.source.amp</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/zsh</string>
        <string>/Users/you/.tokeneater/scripts/amp.sh</string>
    </array>
    <key>StartInterval</key>
    <integer>300</integer>
    <key>RunAtLoad</key>
    <true/>
    <key>StandardOutPath</key>
    <string>/Users/you/.tokeneater/logs/amp.log</string>
    <key>StandardErrorPath</key>
    <string>/Users/you/.tokeneater/logs/amp.log</string>
</dict>
</plist>
```

Save it as `~/Library/LaunchAgents/dev.tokeneater.source.amp.plist` (paths inside must be absolute: launchd does not expand `~`), then:

```bash
plutil -lint ~/Library/LaunchAgents/dev.tokeneater.source.amp.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/dev.tokeneater.source.amp.plist
launchctl print gui/$(id -u)/dev.tokeneater.source.amp | grep -E "state|last exit code"
```

launchd runs with a minimal `PATH` (`/usr/bin:/bin:/usr/sbin:/sbin`) and without your shell profile: call tools by their absolute path or set `PATH` at the top of the script, and read secrets from the macOS Keychain (`security find-generic-password -s <service> -w`) rather than from environment variables. Never put a token or a key in the JSON file: it is a plain file that any app on your Mac can read.

To stop it: `launchctl bootout gui/$(id -u)/dev.tokeneater.source.amp`, then delete the plist, the script and the JSON file.

## Removing a source

Settings > Providers > the source's card > Remove. TokenEater forgets the source, its layouts, its alerts and its caches. Your file, your script and your LaunchAgent stay where they are: stop the script yourself if you no longer need it.

## The widget

The **Provider Usage** widget shows Codex or any of your sources: add it, then pick the provider in Edit Widget. It reads the copy TokenEater keeps in its shared folder, never your file directly.
