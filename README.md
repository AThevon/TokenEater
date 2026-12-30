<p align="center">
  <img src="TokenEaterApp/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="128" height="128" alt="TokenEater">
</p>

<h1 align="center">TokenEater</h1>

<p align="center">
  <strong>Monitor your Claude, Codex, GitHub Copilot and Gemini usage limits, and any tool you add, right from your macOS desktop.</strong>
</p>

<p align="center">
  <a href="https://tokeneater.athevon.dev">Website</a> ·
  <a href="#install">Install</a> ·
  <a href="#what-you-get">Features</a> ·
  <a href="#privacy-read-only-usage-calls">Privacy</a> ·
  <a href="https://tokeneater.athevon.dev/en/docs">Docs</a> ·
  <a href="https://github.com/AThevon/TokenEater/releases">Releases</a>
</p>

<p align="center"><sub>Made by <a href="https://athevon.dev/en">Adrien Thevon</a>, also available for freelance projects, mobile and web: <a href="https://athevon.dev/en/contact">start a project</a>.</sub></p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B-111?logo=apple&logoColor=white" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white" alt="Swift 5.9">
  <img src="https://img.shields.io/badge/WidgetKit-native-007AFF?logo=apple&logoColor=white" alt="WidgetKit">
  <img src="https://img.shields.io/badge/Claude-Pro%20%2F%20Max%20%2F%20Ultra%20%2F%20Team-D97706" alt="Claude Pro / Max / Ultra / Team">
  <img src="https://img.shields.io/badge/Codex-ChatGPT%20sign--in-10A37F" alt="OpenAI Codex with ChatGPT sign-in">
  <img src="https://img.shields.io/badge/GitHub%20Copilot-gh%20login-6E40C9?logo=githubcopilot&logoColor=white" alt="GitHub Copilot through your gh login">
  <img src="https://img.shields.io/badge/Gemini-Antigravity%20%2F%20Code%20Assist-4285F4?logo=googlegemini&logoColor=white" alt="Gemini through Antigravity or Code Assist">
  <img src="https://img.shields.io/github/downloads/AThevon/TokenEater/total?color=F97316" alt="Downloads">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License">
  <img src="https://img.shields.io/github/v/release/AThevon/TokenEater?color=F97316" alt="Release">
  <a href="https://github.com/sponsors/AThevon"><img src="https://img.shields.io/badge/Sponsor-EA4AAA?logo=githubsponsors&logoColor=white" alt="Sponsor on GitHub"></a>
</p>

---

> **Requires at least one of: a Claude Pro, Max, Ultra or Team plan, the Codex CLI signed in with ChatGPT, a GitHub Copilot plan, or Gemini through Antigravity or a Code Assist licence.** Any one is enough, and any other tool can join as your own source. Claude's free plan does not expose usage data, and Codex API-key accounts have no usage windows to track.

<!--
Screenshots slot. Four shots, ~200px wide each, dropped into docs/assets/readme/:
  popover.png    (menu bar + popover dashboard)
  monitoring.png (main window, Monitoring space)
  watchers.png   (Agent Watchers overlay over a desktop)
  widgets.png    (desktop widgets)
Then wire them here as a centered row:
<p align="center">
  <img src="docs/assets/readme/popover.png" width="200" alt="...">
  ...
</p>
-->

## What you get

A native menu bar app, desktop widgets, and a floating overlay that track your Claude, OpenAI Codex, GitHub Copilot and Gemini usage in real time, side by side or one at a time.

- **Menu bar.** Live percentages with color-coded thresholds, and a popover dashboard you compose element by element (rings, chips, arcs, pacing bars at full, half, or third width), start from built-in templates, and save as your own.
- **Dashboard.** A four-space window (Monitoring / History / Studio / Settings) with flippable tiles, 7-day sparklines, peak day, and a pacing-vs-equilibrium graph. Its blocks reorder and hide from Studio, like the popover and the menu bar.
- **Every provider, one app.** Claude, OpenAI Codex, GitHub Copilot and Gemini are equals: the menu bar, the popover, the dashboard, widgets and notifications cover them all, each with its own mark so its numbers never read as another's. A mode per provider scopes every surface at once, All puts them side by side (one compact row each from three on), and each mode keeps its own layouts. Track only one and you never see a trace of the others. Copilot and Gemini start off: turn them on in Settings > Providers.
- **Every Claude plan.** On Claude Ultra, which has a weekly limit and no 5-hour window, the week takes the big dashboard card, every 5-hour slot in the popover and menu bar shows the week instead, and Studio says so.
- **Several Claude accounts.** Track another Claude Code login kept in its own `CLAUDE_CONFIG_DIR`, with a name and colour you choose, next to your main account in the menu bar, popover, dashboard, notifications and History. Your main account can live in a custom config folder too.
- **History.** Combined Claude Code and Codex tokens from local session logs: a stacked chart by model, project ranking, session counts, and cache hit rate, filterable by Claude family or Codex model across 24h to 90d ranges. Claude Code runs on another machine too? Add a synced copy of its `~/.claude/projects` as a History folder and those sessions count, each one once. The History widget shows the combined daily totals.
- **Your own sources.** Any other tool with a limit (Amp, Cursor, an internal API, prepaid credits) can join through a small script of yours that writes a JSON file. Settings > Providers > Add your own source hands your coding agent a ready-made prompt to write and schedule that script, then checks the file live as it lands. See [Custom sources](docs/custom-sources.md).
- **Widgets.** Native WidgetKit gauges, progress bars, and pacing, refreshed reactively, with a Codex Usage widget alongside the Claude ones, a Claude Account widget you point at any tracked account, and a Provider Usage widget for Codex, GitHub Copilot, Gemini or any of your own sources.
- **Agent Watchers.** A floating overlay of your live Claude Code sessions, terminals and VSCode-family extensions alike. Click a session to jump to its terminal or editor (Terminal, iTerm2, Ghostty, tmux, Kitty, WezTerm); a session in the VS Code extension opens on its own panel, in VS Code and its forks (Cursor, Windsurf, VSCodium). Right-click for quick actions. Each card says whether its session is working, done, or needs you. They can also keep your Mac awake while a session is working.
- **Smart Color.** Blends how much you have used with how fast you are burning, so the color warns you before the number does. Three temperaments set how cautious it is.
- **Smart pacing.** Are you burning through tokens or cruising? Four zones: chill, on track, warning, hot.
- **Themes.** Four presets plus full custom colors, a glow or flat look, and configurable warning thresholds.
- **Notifications.** Per-event toggles for each provider: escalation, recovery, pacing, scheduled reset reminders, extra credits, token expiry. Every alert names the provider it is about, and the account once you track several.

Everything in detail on the [website](https://tokeneater.athevon.dev).

## Install

### Download DMG (recommended)

**[Download TokenEater.dmg](https://github.com/AThevon/TokenEater/releases/latest/download/TokenEater.dmg)**

Open the DMG, drag TokenEater to Applications, and launch it. The DMG is signed with a Developer ID and notarized by Apple, so Gatekeeper lets it run on first launch without any extra steps.

### Homebrew

```bash
brew tap AThevon/tokeneater
brew trust AThevon/tokeneater
brew install --cask tokeneater
```

> `brew trust` is required on Homebrew 6.0+, which no longer loads a third-party tap until you trust it.

### First setup

**Prerequisites:** at least one of [Claude Code](https://docs.anthropic.com/en/docs/claude-code) signed in on a **Pro, Max, Ultra, or Team plan** (`claude` then `/login`), the [Codex CLI](https://github.com/openai/codex) signed in with your **ChatGPT account** (`codex login`), the [GitHub CLI](https://cli.github.com) signed in to an account with a **Copilot plan** (`gh auth login`), or Gemini through **Antigravity** (`agy`) or **Gemini CLI** with a Code Assist licence (`gemini`).

1. Open TokenEater: a guided setup detects the providers on your Mac and walks you through connecting the ones you use
2. Right-click on the desktop > **Edit Widgets** > search "TokenEater"

## Update

TokenEater checks for updates automatically. When a new version is available, a modal lets you download and install it in-app; macOS will ask for your admin password to replace the app in `/Applications`.

If you installed via Homebrew: `brew update && brew upgrade --cask tokeneater`

## Uninstall

Delete `TokenEater.app` from Applications, then optionally clean up shared data:

```bash
rm -rf /Applications/TokenEater.app
rm -rf ~/Library/Application\ Support/com.tokeneater.shared
```

If you installed via Homebrew: `brew uninstall --cask tokeneater`. For a complete wipe, caches and widget state included, use the clean reset in the [troubleshooting guide](docs/TROUBLESHOOTING.md).

## Build it yourself

```bash
git clone https://github.com/AThevon/TokenEater.git
cd TokenEater
./build.sh
```

The script checks Xcode, installs XcodeGen if needed, and assembles the app. Local builds are not notarized, so Gatekeeper blocks the first launch (right-click > Open, or System Settings > Privacy & Security > Open Anyway). The step-by-step walkthrough is in [`SETUP.md`](SETUP.md).

## Privacy: read-only usage calls

TokenEater reads the **OAuth access token** Claude Code already keeps in your macOS Keychain, the same token Claude Code itself uses. The read goes through Apple's own `security` tool, so if macOS asks you to allow that access, the dialog names `security`: click **Always Allow**. TokenEater never asks for that item in its own name.

Everything the app does with the token:

- `GET api.anthropic.com/api/oauth/usage`, your current usage stats
- `GET api.anthropic.com/api/oauth/profile`, your plan info

When Codex tracking is enabled, the app also reads the Codex CLI access token from `~/.codex/auth.json` (or `CODEX_HOME`) and makes one additional authenticated call:

- `GET chatgpt.com/backend-api/wham/usage`, your Codex usage windows and credits

When Gemini tracking is enabled, it runs `agy usage --json` locally, or reads Gemini CLI's token from `~/.gemini/oauth_creds.json` and calls `cloudcode-pa.googleapis.com/v1internal:loadCodeAssist` and `:retrieveUserQuota` (see [Gemini](#gemini)).

These usage and profile calls are read-only. TokenEater does not send messages, read conversations, or modify either account. Each access token is sent only to its own provider. TokenEater never writes to either provider's credentials and never refreshes their tokens: if one expires, open Claude Code or Codex (or run `codex login`) and it picks the new one up. API-key and keyring-only Codex logins are not supported in this version.

Each additional Claude account is read the same way, from its own config folder and its own Keychain item, and only after you click Connect (see [Several Claude accounts](#several-claude-accounts-or-a-claude_config_dir)).

Widgets read local JSON files with no network or Keychain access. The Codex widget reads `codex.json` for usage and `shared.json` for theme preferences; its cache contains no token, email, or account ID. The same goes for the per-account files (`shared-acct-*.json`) and for the diagnostic you copy from Settings: no email, account ID or organization. The account names you choose are stored in `shared.json` so the Claude Account widget can list them, so pick names you are fine having on disk. History reads Claude Code and Codex local session logs without uploading them; Agent Watchers reads Claude Code sessions.

Anthropic does not offer a third-party OAuth flow or scoped tokens yet, so reading the existing token is the only way an app like this can exist. If scoped tokens become available, TokenEater will adopt them immediately. The relevant code is short and auditable: keychain access in [`SecurityCLIReader.swift`](Shared/Services/SecurityCLIReader.swift) and [`TokenProvider.swift`](Shared/Services/TokenProvider.swift), the Claude calls in [`APIClient.swift`](Shared/Services/APIClient.swift), and Codex access in [`CodexAuthReader.swift`](Shared/Services/CodexAuthReader.swift) and [`CodexAPIClient.swift`](Shared/Services/CodexAPIClient.swift).

## Codex setup and widgets

Sign in to the Codex CLI with your ChatGPT account. TokenEater enables Codex tracking automatically on the first launch that detects that login. If you sign in later, turn it on under **Settings > Providers**, where each provider has its own tracking switch and the coverage matrix shows what each feature does on each one. Agent Watchers stay a Claude Code feature: they read Claude Code's own session processes, which Codex has no equivalent of. The onboarding wizard sets up either provider or both, and you can finish it with Codex alone.

History includes local sessions from both providers, independently of quota authentication. It reads Codex `sessions/` and `archived_sessions/` under `CODEX_HOME` (default `~/.codex`). `All` sums uncached input, cache writes, and output tokens for both providers. Only cache reads count as reused tokens in the cache breakdown. Guardian / auto-review sessions are excluded from all History statistics and the History widget. Reasoning tokens are already included in Codex output. Models are discovered from the logs and have individual filters. The History widget receives seven calendar-day totals from the app, refreshed every minute while TokenEater runs; it does not read session files itself.

In **Edit Widgets > TokenEater**, choose **Codex Usage** (small or medium) alongside **Claude Overview**, **Claude Session Ring**, or the other Claude widgets. Existing Claude widgets keep their identity when upgrading; only their gallery names change. Codex windows are labelled by duration, so weekly-only plans show a weekly window rather than an invented five-hour session.

## GitHub Copilot

TokenEater can also track GitHub Copilot's monthly quotas: premium requests (or AI credits on plans billed in credits since June 2026), plus chat and code completions on the Free plan. It is off until you turn it on in **Settings > Providers**, which always lists it. The onboarding and the dashboard only suggest it when a Copilot tool is on your Mac (the Copilot CLI or an editor plugin), not for a bare GitHub CLI login, since most GitHub users have no Copilot plan; if yours comes through `gh` alone, turn it on in Settings and the first refresh says plainly whether the account has a Copilot plan.

The login is read, never created or refreshed, in this order: the GitHub CLI's Keychain item (`gh auth login`), read through `/usr/bin/security` like Claude Code's, then `~/.config/gh/hosts.yml` (`--insecure-storage`), then the editor plugins' `~/.config/github-copilot/apps.json` or `hosts.json`, then `~/.copilot/config.json` when the Copilot CLI stores its token in plain text. TokenEater never runs `gh` and never touches the Copilot CLI's own Keychain item or VS Code's storage. Classic `ghp_` personal access tokens are skipped, since GitHub refuses them for this.

With that login it makes one read-only call, `GET api.github.com/copilot_internal/user` (`api.<host>` for a GitHub Enterprise host your `hosts.yml` names). The endpoint is the one GitHub's own Copilot clients read, and it is undocumented: its shape is watched weekly by the [contract canary](Tools/contract-check/README.md) so a change is caught quickly. The account name GitHub returns is never decoded, and the widget's cache (`provider-copilot.json`) holds no token or identity. If GitHub refuses the login, sign in again with `gh auth login` (or from the tool that holds it). Copilot gets the same surfaces as Codex: its own mode, a popover section, menu bar segments, alerts and the Provider Usage widget. History and Agent Watchers stay Claude and Codex features. The code is in [`CopilotAuthReader.swift`](Shared/Services/CopilotAuthReader.swift), [`CopilotKeychainReader.swift`](Shared/Services/CopilotKeychainReader.swift) and [`CopilotAPIClient.swift`](Shared/Services/CopilotAPIClient.swift).
## Gemini

Gemini is off until you turn it on in **Settings > Providers**, which always lists it and says which of its two sources it reads. The onboarding and the dashboard only suggest it when Gemini is really on your Mac (Antigravity's `agy`, or Gemini CLI's `~/.gemini` folder) with a login TokenEater can read.

- **Personal Google accounts, through Antigravity.** TokenEater runs `agy usage --json` (agy 1.5.22 or later), the usage report Google documents for scripts, and reads the 5-hour and weekly windows of each model family (Gemini, and Claude and GPT). It finds `agy` in the usual install folders, since an app has no shell `PATH`, and runs it with stdin closed, auto-update off, no way to open a browser, a 60 second timeout, at most once a minute and never faster than your refresh interval. If `agy` is signed out or signed in with an API key, the card says so and gives you the command; it does not retry in a loop. Run `agy` once yourself to sign in.
- **Code Assist Standard and Enterprise, through Gemini CLI.** TokenEater reads the access token Gemini CLI keeps in `~/.gemini/oauth_creds.json` and, only while its `expiry_date` is in the future, calls `POST cloudcode-pa.googleapis.com/v1internal:loadCodeAssist` (your tier and project) then `:retrieveUserQuota` (a daily window per model). It never refreshes that token: Gemini CLI renews it, for an hour, each time it runs, so after an hour away TokenEater keeps your last numbers, dated, and tells you to run `gemini` once. If your licence needs a Google Cloud project, set it on the Gemini card (an app does not see `GOOGLE_CLOUD_PROJECT`). Since June 2026 Google answers personal accounts here with `UNSUPPORTED_CLIENT` or `SUBSCRIPTION_REQUIRED`; TokenEater points those to Antigravity instead.

When both are there, Antigravity wins; if `agy` cannot report, TokenEater falls back to Gemini CLI's login in the same refresh and asks `agy` again an hour later. Neither the agy report nor the Code Assist calls are public, stable APIs: their shapes are written down in [`Tools/contract-check/read-set.json`](Tools/contract-check/read-set.json), and gemini-cli's Code Assist types are watched upstream, so a change shows up as a pull request rather than an empty card. Gemini has no History (Antigravity keeps no token counts on disk) and no Agent Watchers. Nothing about the account (email, project, token) goes into `provider-gemini.json`, the widget's cache.

## Several Claude accounts, or a CLAUDE_CONFIG_DIR

Claude Code keeps one login per config folder: `~/.claude` by default, or the folder `CLAUDE_CONFIG_DIR` points at. TokenEater tracks one Claude account per folder.

**Track another account.** Go to **Settings > Providers > Track another Claude account…**. It lists your `~/.claude-*` folders and whether each one holds a login; **Choose a folder…** covers any other path. If a folder has no login yet, copy the command shown (for example `CLAUDE_CONFIG_DIR=~/.claude-work claude`), run `/login` in it, then come back. Click **Connect**, then give the account a name (12 characters at most) and a colour, and leave **Add to the menu bar** checked to see it there right away. The colour marks the account everywhere; the numbers keep their usual risk colours. In the menu bar each account's numbers follow a ring of its colour, with no name (a monochrome bar adds the account's initial), and hovering the bar lists the names. **Studio > Menu bar > Show account ring** hides it. When two accounts wear the same or a close colour, the colour picker says so. From the account's row you can rename it, pause it (it keeps its last numbers) or remove it. Notifications share one set of thresholds, with a switch per account under **Settings > Notifications**.

**Point your main account at a custom folder.** If you run Claude Code with `CLAUDE_CONFIG_DIR` set, open **Settings > Providers**, click **Change…** next to the Claude card's folder, and pick that folder. The token, History and Agent Watchers follow it, and TokenEater reads only that folder's login (not the Claude desktop app's). **Back to ~/.claude** restores the default. The first-run setup offers the same choice.

**Claude Code on another machine too.** Usage numbers come from Anthropic, so they already count a home server, a remote dev box or a second Mac signed in to the same account. History reads transcripts on disk, so it only sees this Mac's. Keep a copy of the other machine's `~/.claude/projects` in sync (`rsync -a`, Syncthing, a shared drive), then open **Settings > Providers**, click **History folders…** under the account's folder and add it. History and the dashboard's insights count it too, a session found in two folders counts once, and a folder that is missing (a share not mounted) is skipped until it is back. TokenEater never syncs anything itself.

**What is read, and when.** Nothing before you click Connect: the folder list only checks that a Keychain item exists, without opening it. Connect reads that folder's login once, through Apple's `security` tool on the folder's own Keychain item (`Claude Code-credentials-` followed by a short hash of the path), or from the folder's `.credentials.json`, then asks Anthropic which account it is, so the same account cannot be added twice. macOS may ask once per account: click **Always Allow**. After that, each account makes the same two read-only calls as the main one.

**Switching logins.** With one account, TokenEater follows whatever login is active. With two or more, each account stays tied to the login it was connected with: if a folder signs in to another account, its numbers pause until you switch back or click **Use this account** in its row.

**Expired login.** TokenEater never renews a login. Run Claude Code on that folder once (TokenEater shows the exact command, `CLAUDE_CONFIG_DIR=<folder> claude`) and it picks the new token up.

**Widget.** In **Edit Widgets > TokenEater**, add **Claude Account**, then right-click it > **Edit Widget** to choose the account. Place it once per account. The other Claude widgets follow the main account.

## If something breaks

| Symptom | Cause | Fix |
|---------|-------|-----|
| "Rate limited" or "API unavailable" | Your OAuth token has hit its per-token request limit | Run `claude /login` for a fresh token; TokenEater detects the change and recovers within seconds |
| Keychain popup asking to access "Claude Code-credentials" | macOS asks before Apple's `security` tool hands TokenEater your Claude Code token | Click **Always Allow** in the dialog that names `security`. If the dialog names TokenEater and keeps coming back, update TokenEater |
| "Authorization needed" that will not go away | A cached credential went stale, or a second Keychain item shadows your login | **Settings > Providers > Reset connection**: it rereads everything from scratch and keeps all your settings. **Copy diagnostic** says which case you are in |
| Widget stuck or not updating | macOS caches widget extensions aggressively | Remove the widget, run the clean reset, re-add the widget |

Anything deeper, including the full clean reset that wipes caches, preferences, and widget state, lives in the [troubleshooting guide](docs/TROUBLESHOOTING.md).

## Documentation

- [Setup](SETUP.md), building from source step by step
- [Troubleshooting](docs/TROUBLESHOOTING.md), common fixes and the clean reset
- [Custom sources](docs/custom-sources.md), the file format for tracking any other tool
- [Contributing](CONTRIBUTING.md), workflow, commit conventions, and testing
- [AGENTS.md](AGENTS.md), architecture, data flow, and the SwiftUI rules, for contributors and AI agents alike
- [Design system](docs/design/MASTER.md), how the windows are built and colored

## Contributing

Contributions are welcome: bug reports, feature ideas, and code PRs all help. Start with [`CONTRIBUTING.md`](CONTRIBUTING.md); it covers the workflow and a few SwiftUI rules worth knowing before touching the code.

## Support

TokenEater is free and open source. If it saves you from hitting your limits blindly, you can [sponsor its development on GitHub](https://github.com/sponsors/AThevon).

## License

MIT

---

<p align="center">
  Built by <a href="https://athevon.dev/en"><strong>Adrien Thevon</strong></a>, product engineer.
  <br />
  <sub>
    Also mine:
    <a href="https://github.com/AThevon/genjutsu">genjutsu</a>, creative coding skills for Claude
    &nbsp;·&nbsp;
    <a href="https://github.com/AThevon/worktigre">worktigre</a>, a git worktree manager
  </sub>
</p>
