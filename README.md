<div align="center">

<a href="https://github.com/NullKindLabs/openfall/releases/latest">
  <img src="assets/github/hero.svg" alt="Windwake — Say it, and your computer does it." width="100%">
</a>

<br>

[![Version](https://img.shields.io/badge/version-v0.0.2-5EAAFF?style=flat-square&labelColor=0C1F42)](https://github.com/NullKindLabs/openfall/releases/tag/v0.0.2)
[![Platform](https://img.shields.io/badge/platform-macOS%2026%2B%20%C2%B7%20Windows%2011%20%C2%B7%20Linux%20test%20builds-E5FAFF?style=flat-square&labelColor=0C1F42)](#platforms)
[![Speech](https://img.shields.io/badge/speech-on%20device-55D6A0?style=flat-square&labelColor=0C1F42)](#privacy)
[![License](https://img.shields.io/badge/license-MIT-94D9FF?style=flat-square&labelColor=0C1F42)](LICENSE)
[![Swift](https://img.shields.io/badge/SwiftUI-Native-63CBFF?style=flat-square&labelColor=0C1F42)](#architecture)

<p><strong>Press ⌥Space on macOS (or Ctrl+Alt+Space on Windows/Linux), say or type what you want, and stay in control.</strong><br>
Windwake (formerly Openfall) opens your apps and sites, reads window controls through the operating system's Accessibility APIs, acts step by step with your guardrails, and reports honest results.</p>

<p>
  <a href="#platforms"><strong>Platforms</strong></a> ·
  <a href="#features"><strong>Features</strong></a> ·
  <a href="#install"><strong>Install</strong></a> ·
  <a href="#provider-setup"><strong>Providers</strong></a> ·
  <a href="#permissions"><strong>Permissions</strong></a> ·
  <a href="#privacy"><strong>Privacy</strong></a> ·
  <a href="#keyboard-and-voice"><strong>Keyboard and voice</strong></a> ·
  <a href="#testing"><strong>Testing</strong></a> ·
  <a href="#build-from-source"><strong>Build</strong></a>
</p>

</div>

> **Early release.** Windwake operates real apps and can make mistakes. Watch what it does, keep *Ask before something serious* on, and note that Windwake defaults to **Accessibility-only** observation on macOS. Optional **Screenshot**, **Live**, and **Adaptive** modes use native macOS ScreenCaptureKit only when you enable them; the Windows/Linux desktop app does not implement screen capture at all.

## Platforms

| Platform | App | Support status |
| --- | --- | --- |
| **macOS 26+ on Apple silicon** | Native SwiftUI app in `Sources/` | Full macOS feature set (with the limits below); official `v*` tag release builds an unsigned DMG via `release.yml` |
| **Windows 11 x64** | Python 3.11+ / PySide6 desktop app in `desktop/` | **Test builds only**: non-publishing CI zip (and optional Inno Setup installer) built on a Windows Server 2025 image compatible with Windows 11 |
| **Linux x64 (X11 or Wayland)** | Python 3.11+ / PySide6 desktop app in `desktop/` | **Test builds only**: non-publishing CI tarball and optional `.deb`; requires system `python3-gi` and desktop packages |

The desktop app shares a portable engine (policy, intake, local commands, site/history matching, providers, agent loop, storage) with native Linux AT-SPI/X11/portal and Windows UI Automation adapters plus the Airflow PySide6 UI. It is a focused subset of the macOS feature set: no screen capture/replay, no Watch & Learn workflows or triggers, no local memory, no wake phrase/spoken responses, and no Control Center overlay/undo/steering/file drops. See [docs/platform-support.md](docs/platform-support.md) for the complete feature-by-feature matrix and limits, [desktop/README.md](desktop/README.md) for desktop behavior, and [desktop/BUILD.md](desktop/BUILD.md) for desktop build/test/package instructions.

## Features

### Tasks and local commands

- **⌥Space** (macOS) or **Ctrl+Alt+Space** (Windows/Linux) opens the request bar. Simple local commands — opening apps, known sites, web searches, exact percentage calculations and browser-history “Open my …” matches — work **without any cloud provider**.
- Tasks run step by step with visible progress, approvals, questions, **Stop**, and a hard **30-step** limit. On macOS the loop can propose one JSON step or up to five same-screen click/type/press steps; the desktop loop has the same bounds and failure/duplicate guards. There is no shell, script or arbitrary command step.
- **macOS** also has a Workspace dashboard for session/queued tasks, estimates (never a billing ledger), retry/steer/pause/resume and verified undo. **Windows/Linux** keep session history in memory only, with Run again/Clear, and do not read macOS workflow files.

### Controls and approvals

- **macOS** has the Control Center: numbered controls, an A–L/1–10 grid, off-by-default dwell clicking, guarded pointer gestures, mouse takeover/return, careful/balanced/fast pacing, background preference, voice/pointer control commands, high-contrast overlay and VoiceOver announcements. Pause/resume/steer/undo and explicit Finder **Copy or move file…** are implemented with execution-boundary policy checks; undo covers verified text, scroll, checkbox and supported window changes only, and file moves are single-file, confirmed and have no rollback claim.
- **Windows/Linux** read the target window through accessibility trees (Linux **AT-SPI**, Windows **UI Automation**) and perform verified click/type/press/scroll with target re-checking; Linux X11 uses XTest, Wayland uses the RemoteDesktop portal for keys/scroll, and Windows uses Win32 input helpers. There is no desktop Control Center overlay, numbered/grid/dwell UI, pointer takeover, undo/steering, or file-drop UI.
- Approvals are enforced in code, not in the model prompt: *Ask before something serious* is **on** by default; *Ask before each new app or site* is off. Password fields, password managers, terminals, system settings/registry editors, unsafe URLs, non-HTTPS public addresses and credential-bearing URLs are refused. A spoken “yes” never approves anything.

### Teaching, workflows and triggers (macOS only)

- **Watch & Learn** records semantic Accessibility actions in one explicitly consented app (no keyboard hook, no raw keys, no secure/sensitive fields; typed text becomes an empty required parameter). Drafts must be reviewed before saving and are capped at 30 actions/20 minutes.
- **Workflows** are local validated definitions with parameters, aliases/quicklinks and import/export review. Every replayed step still goes through code policy and approvals; unattended runs defer at the first approval requirement instead of auto-approving. Shares are validated but not cryptographically signed.
- **Triggers** are off until **Triggers** is enabled in Automations: 30-second schedule checks, app-launch notifications, vnode file/folder watches, explicit-opt-in clipboard `changeCount` checks (clipboard contents are never read), and opt-in EventKit calendar checks (15-second poll + observer) while Windwake is running. State/queues are in memory only; there is no background daemon after quit. **Windows/Linux have no teaching, saved workflows, aliases or triggers.**

### Local and cloud providers

- **macOS** supports OpenCode Go, OpenCode Console, optional Sign in with ChatGPT (browser OAuth PKCE S256, `store: false`, Keychain storage), OpenAI API, Anthropic, Gemini, OpenRouter, Groq, Mistral, DeepSeek, custom endpoints, and local loopback providers (Ollama, LM Studio, llama.cpp, MLX, local OpenAI-compatible). It adds explicit routing (general/reasoning/vision), local-only/hybrid egress modes, budgets, authorized-only fallback and an explicit GGUF library/download manager. Keys live in Keychain only when saved.
- **Windows/Linux** support **Local model** (loopback OpenAI-compatible, e.g. Ollama/llama.cpp), **OpenCode Go**, **OpenCode Console**, and **OpenAI-compatible cloud** (HTTPS + API key). Catalogs refresh only on request, are searchable/cached with stale indicators, and accept manual exact model IDs. Keys are stored only on **Save key** in Secret Service (Linux) or Credential Manager (Windows); otherwise they stay in memory and never enter preferences files. There is no ChatGPT OAuth/Responses transport, native Anthropic/Gemini/etc. provider, budgets/routing/fallback, GGUF manager or vision; streaming and proxy environment variables are not used.
- **All platforms:** Windwake never switches provider or model automatically on failure or when a saved model disappears, and a running task keeps the model it started with. Missing credentials do not disable typing or local commands. macOS budget ledgers are in memory and reset on restart; a reply already in flight may finish.

### Voice

- **macOS** uses the pinned **transcription-only Afterquill** bundle at `Contents/Resources/speech/`; no model weights are bundled. Models are downloaded or imported only on explicit action. Optional wake listening is off by default; built-in names are **“Hey Windwake”** and legacy **“Hey Openfall”**, with custom aliases. It also supports push-to-talk/hands-free input modes, display-only partials, final-only commands, editable previews, secure-field-guarded contextual dictation, personal dictionary/snippets, language/Hinglish normalization, local spoken responses/read selection, microphone picker, quiet-speech/noise handling and battery/performance controls.
- **Windows/Linux** use an external local `whisper-cli` executable and ggml model configured in Settings → Voice; **no model or binary is bundled or downloaded**. Listening starts only from an explicit click, is capped at 30 seconds, writes a private 16 kHz mono temporary WAV, deletes it after local transcription, shows an editable preview, and runs after a short grace period unless typing/Esc cancels. There is no always-on wake phrase, background listening, speech synthesis, contextual dictation or custom alias support. Spoken approvals are refused; spoken “stop”/“never mind” work. POSIX fixture tests cover the CLI path; Windows WinMM capture needs real-hardware validation.

### Memory

- **macOS** local personal memory is **off by default** and opt-in. It stores user-edited/imported aliases, preferences, corrections, folders and task context with expiry (default 90 days) in a private local file (`~/Library/Application Support/app.openfall.desktop/memory.json`). Secrets are rejected, nothing is learned automatically, private mode disables reads/writes, and entries can be pruned, exported or wiped. There is no cloud sync; when enabled and non-private, relevant entries are included in the prompt sent to the chosen provider for that task.
- **Windows/Linux** have no persistent personal memory. Only in-memory session history plus non-secret local preferences/catalog cache exist.

## Screenshots

Real macOS 26 screenshots of **Windwake** (Airflow dark UI and Highwind Ice icon) have not yet been captured on an Apple silicon Mac. No mockups are presented as app screenshots here. Windows/Linux UI tests render widgets offscreen in memory and intentionally commit no screenshots.

<details>
<summary>Legacy Openfall v0.0.2 screenshots (pre-rename reference only)</summary>

<p>These images show the previous Openfall UI before the Windwake rename, Airflow dark UI, and Highwind Ice icon.</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/github/home-dark.png">
  <img src="assets/github/home.png" alt="Legacy Openfall v0.0.2 window screenshot" width="640">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/github/bar-dark.png">
  <img src="assets/github/bar.png" alt="Legacy Openfall v0.0.2 bar screenshot" width="820">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/github/permissions-dark.png">
  <img src="assets/github/permissions.png" alt="Legacy Openfall v0.0.2 permissions screenshot" width="560">
</picture>

</details>

## Install

### macOS (Apple silicon, macOS 26+)

> **You need:** an Apple silicon Mac with **macOS 26 or later** and Xcode 26 / Swift 6.2 or later to build. Typing and local app/site commands work without a cloud key. Longer AI tasks need a configured provider key.

1. Download **`Windwake-0.0.2-arm64.dmg`** (or the matching release version) from [Releases](https://github.com/NullKindLabs/openfall/releases/latest).
2. Open it and drag **Windwake** into **Applications**.
3. Open Windwake. Unsigned/local builds are **not notarized by Apple**, so macOS blocks the first launch. Go to **System Settings → Privacy & Security → Open Anyway**.
4. Grant **Accessibility** access for tasks, and **Microphone** access only if you want voice.
5. Configure your AI provider in Settings (see [Provider setup](#provider-setup)).

To verify the download, place `SHA256SUMS.txt` next to the DMG and run:

```sh
shasum -a 256 -c SHA256SUMS.txt
```

> **Upgrading from Openfall.** Windwake intentionally preserves `CFBundleIdentifier` (`app.openfall.desktop`), the executable name (`Openfall`), the local signing identity (`Openfall Local Signing`), Keychain service/account entries, `UserDefaults` preferences, and `~/Library/Application Support/Openfall/workflows.json` so existing permissions, saved keys, and workflows survive upgrades. Local memory uses the preserved `app.openfall.desktop` Application Support folder.

### Windows 11 and Linux test builds

Windows 11 and Linux builds are produced as **non-publishing test artifacts** by the PR/manual three-platform CI workflow; no Windows/Linux release is published yet. Open the PR's **Checks → CI** run, open the summary, and download the platform artifact for the exact commit:

- `windwake-windows-x64-<version>-<full-commit>`: extract the zip and run `Windwake/Windwake.exe` (unsigned test build; see [desktop/BUILD.md](desktop/BUILD.md) for prerequisites and optional Inno Setup installer).
- `windwake-linux-x64-<version>-<full-commit>`: extract `Windwake-linux-x86_64.tar.gz` and run `Windwake-linux-x86_64/windwake`, or install the optional `.deb`. Linux requires system `python3-gi` plus the runtime packages listed in [desktop/BUILD.md](desktop/BUILD.md) (AT-SPI, GTK4, X11/XTest or portals, PipeWire/ALSA, Secret Service); see [desktop/README.md](desktop/README.md) for Linux/Windows behavior and limits.
- `windwake-macos-arm64-<version>-<full-commit>`: unsigned macOS DMG test build.
- `windwake-checksums-<version>-<full-commit>`: combined `SHA256SUMS.txt` + retrieval notes.

Each platform artifact contains `BUILD-INFO.txt` and `SHA256SUMS.txt`. Verify after extracting with `shasum -a 256 -c SHA256SUMS.txt` (macOS), `sha256sum -c SHA256SUMS.txt` (Linux/Git Bash), or `python scripts/check-ci-checksums.py <extracted-dir>` on any platform. Windows without Git Bash can compare `Get-FileHash -Algorithm SHA256 <file>` with `SHA256SUMS.txt`. See [docs/next-ci.md](docs/next-ci.md) for artifact names, retention and retrieval details.

## Provider setup

- **OpenCode Go**, **OpenCode Console** and optional **Sign in with ChatGPT** on macOS are kept independent. Windwake never switches plans, providers or models automatically on failure or when a saved model disappears; the Windows/Linux desktop app supports the explicit subset described above.
- On macOS, OpenCode keys are stored in your Keychain (under the preserved `app.openfall.desktop` service) only when you press **Save**; without Save, keys stay in memory until Windwake quits. ChatGPT uses the browser OAuth PKCE S256 flow with loopback callback only, `store: false` streaming Responses inference, and Keychain token storage per profile — never importing Codex credentials or proxying web sessions. Desktop keys are stored only on **Save key** in libsecret/Secret Service or Windows Credential Manager; otherwise they remain in memory for the session.
- Model catalogs are fetched dynamically only on request/Refresh from OpenCode (`go/v1/models`, `v1/models`), OpenAI (`/v1/models`) and the other configured providers on macOS, with search, caching, stale indicators, typed errors and manual exact-ID entry. Desktop supports the same refresh/cache/manual-ID workflow for its four providers. Keep the AI reasoning model choice separate from local speech transcription.
- Missing provider credentials do **not** disable typing or local commands (`open Calculator`, known sites, web searches).

## Local speech

- On macOS, Windwake replaces Hex with a pinned, **transcription-only Afterquill** package bundled at `Contents/Resources/speech/` (`hewn`, `whisper-cli`, `hewn-whisper-helper`, `LICENSES.txt`, `manifest.json`). No `llama-completion` and no model weights are bundled in the app.
- On macOS, speech models are downloaded or imported only on your explicit action. Curated options: **Whisper Small (q5_1, multilingual)** default (~190 MB download) and **Whisper Large v3 (q5_0, multilingual)** (~1.08 GB download). Hex-specific Whisper/Parakeet preferences are migrated cleanly with a notice (`usesParakeet` removed; never silently substitutes Parakeet). Typing works without any speech model installed.
- On macOS, wake listening is a Settings opt-in (off by default) with built-in “Hey Windwake”/legacy “Hey Openfall” names and optional custom aliases. Audio stays on the Mac and is never sent to the reasoning provider; a spoken “yes” never approves a prompt. Duplex suppression mutes the mic while Windwake speaks, so barge-in during speech is via the interrupt button/shortcut or push-to-talk, not the wake phrase.
- On Windows/Linux, speech is an external `whisper-cli` + ggml model configured in Settings → Voice; no model or helper is bundled or downloaded. Listening is explicit click-to-start only (no wake phrase, no background listening, no TTS/spoken responses/dictation), capped at 30 seconds, with the temporary WAV deleted immediately after local transcription.
- Upstream note: Afterquill's `Cargo.toml` and `THIRD_PARTY_NOTICES.md` declare MIT licensing, though no standalone root `LICENSE` file is currently present in `NullKindLabs/afterquill` at pinned commit `239b15e`.

## Permissions

| What | Why | When |
| --- | --- | --- |
| **Accessibility** (macOS) | Read window controls/text, click and type for you | Needed for tasks |
| **Microphone** | Hear your spoken request | Only when voice is used |
| **Screen Recording** (macOS only) | Optional Screenshot, Live, or Adaptive capture and local-only replay | Only when you enable a capture mode (off by default; no audio) |
| *Ask before each new app or site* | Asks before every new app, address and unusual step | Off by default |
| *Ask before something serious* | Asks before paying, and before sending, deleting or running something you did not ask for | On by default |

Screen Recording is never requested in the default **Accessibility** mode and is not implemented on Windows/Linux. Desktop Linux requires `python3-gi`/AT-SPI plus toolkit accessibility enabled for apps (Settings → Accessibility → Screen Reader on GNOME, or `gsettings set org.gnome.desktop.interface toolkit-accessibility true`); Wayland keyboard/scroll and global-hotkey bindings use user-approved XDG portals, and libsecret backs saved keys. Desktop Windows uses built-in UI Automation, WinMM microphone capture and Credential Manager; a non-elevated Windwake cannot control elevated windows (Windows UIPI) and reports the refusal instead of bypassing it.

## Privacy

**Not all processing is local.** Speech transcription and desktop control happen on this computer, while longer AI tasks send text context to your chosen AI provider:

- **Audio stays on this computer.** Spoken requests are transcribed locally and raw audio is never sent to your reasoning provider; temporary WAV files are deleted after transcription.
- **Task text leaves this computer for AI tasks.** Your request, step history, and the readable text and control names of apps granted to the task are sent to your configured AI provider. For browser pages, **this includes off-screen page text**: short pages are sent whole, and pages over 18,000 characters pivot to the in-view portion with `(more above, scroll up to see it)` / `(more below, scroll to see it)` markers. The same applies to the Windows/Linux desktop app’s accessibility-tree observation.
- **Browser history is read in place, read-only, and never copied.** For longer tasks, up to five matching page titles and addresses go to your AI provider **without query or fragment**. You can turn this off in Settings.
- **Never sent without explicit authorization:** password field values (`AXSecureTextField` / password-state controls), contents of ungranted apps, contents of blocked apps (terminals, password managers, System Settings, Keychain Access, Windwake itself), raw audio, or recorded replay video. Video files are **never** uploaded.
- **Opt-in screen capture (macOS only: `Accessibility`, `Screenshot`, `Live`, `Adaptive`):** Accessibility stays the default with zero Screen Recording prompt and zero image payloads. In Screenshot, Live, or Adaptive mode, ScreenCaptureKit captures only your chosen window/app/display with mandatory exclusions, bounded local change detection, **no audio**, and immediate teardown on Stop/Esc/end/error. Still frames leave this Mac **only** after explicit remote visual consent and only when the selected provider model explicitly advertises vision support in its catalog. Optional MP4 replay recording is off by default and stored privately on this Mac (`0700`/`0600`) for local replay only. Windows/Linux do not implement capture, image payloads or replay.
- **macOS privacy controls:** Permission profiles (app/site rules, read-only/private modes), outgoing request previews, network metadata (host/method/purpose/bytes only), capture privacy, configured redaction regions or whole-frame fallback, retention/wipe, and emergency stop. Local-only/hybrid egress modes gate cloud requests; the agent loop rechecks before sends and at action boundaries. Automatic redaction of dynamic Accessibility rectangles is not wired; use configured regions or the sensitive-content whole-frame fallback.
- **Windows/Linux privacy controls:** Accessibility-only observation, approvals, blocked apps/URLs, secret redaction, private local preferences (`0600`/`0700` on POSIX; user ACLs on Windows) with no key fields, OS keyring storage for saved keys, temporary speech WAV cleanup, and no background watcher or always-on microphone. Profiles, read-only/private modes, outgoing previews, wipe and local memory are not implemented on desktop.
- **Browser history and sites:** macOS reads Brave, Chrome, Edge, Vivaldi, Arc, Firefox and Zen in place (`SQLITE_OPEN_READONLY` + `mode=ro&immutable=1`); Windows/Linux read Chromium-family and Firefox history the same way.
- **No telemetry or Windwake account.**

Text on a web page or inside an app can contain prompt injections meant to mislead an AI model. `AgentPolicy` / `desktop/core/policy.py` enforce hard rules in code to guard against mistakes; they are **not a sandbox**.

## Performance

- **macOS:** Accessibility observation reacts to change notifications with bounded retries; opt-in Live capture uses bounded change detection and adaptive sampling with low-power/battery/thermal throttling and a critical-battery pause; replay is capped by duration/storage. Speech has partial/warm-helper/battery-saver controls and latency tracking. Triggers throttle to a 30-second schedule tick (15-second calendar poll) only while explicitly enabled and running. Reduce Motion is honored.
- **Windows/Linux:** no screen/audio capture pipeline and no background polling; UI animations honor Reduce Motion and timers stop when idle/hidden; speech has a 30-second recording cap and one-shot preview grace timer. The PySide6 app is larger than the native macOS app; interactive performance on real hardware has not been benchmarked across all desktops.

## Accessibility

- **macOS:** uses the Accessibility API, VoiceOver labels/announcements/values on Control Center, keyboard-reachable controls, a high-contrast overlay and system Increase Contrast support; Reduce Motion is honored.
- **Windows/Linux:** use native AT-SPI/UI Automation trees and Qt accessible names/descriptions on key surfaces, with keyboard shortcuts for the bar, settings, close and stop, plus Dark/Light/System themes and Reduce Motion.
- **Limits:** apps exposing little or no accessibility tree (games, custom canvases, some Electron/native Wayland apps) cannot be read/driven reliably; macOS can opt into private visual capture with a vision-capable model, while Windows/Linux report insufficient context or stop rather than guessing. Linux Wayland has portal/pointer limits (no native pointer faking; some GTK4 controls without AT-SPI actions are not clickable). Desktop screen-reader audit on real Windows/Linux hardware is still outstanding.

## Keyboard and voice

macOS:

| Do this | To |
| --- | --- |
| `⌥Space` | Open or close the request bar |
| `Return` | Run the typed request |
| `Esc` | Stop the running task, drop the request, or close the bar |
| `⌘,` | Open Settings |
| `⌘W` | Close the bar, or hide the window |
| Say “stop” | Stop the running task |
| Say “never mind” | Drop the request |
| Say “close” | Close the bar |

Windows / Linux desktop:

| Do this | Result |
| --- | --- |
| `Ctrl+Alt+Space` | Open or close the compact bar (global where available; explicit Wayland portal bind in Settings → General) |
| `Return` | Run the typed request / submit an answer |
| `Esc` | Stop the running task, cancel listening, clear the draft, or close the bar |
| `Ctrl+,` | Open Settings |
| `Ctrl+W` | Close/hide the Home window |
| `Ctrl+R` (Home) | Re-check capabilities |
| Say “stop” / “never mind” | Stop the running task or drop the voice preview (voice approvals are always refused) |
| Click the microphone | Start/stop local listening; finished transcript is shown for review, then runs after a short pause unless you type or press Esc |

A spoken “yes” never approves a confirmation prompt on any platform. macOS Control Center adds voice commands such as numbered/grid clicks, pause/resume/stop, undo, scroll, window actions and mouse takeover/return; see [docs/next-control.md](docs/next-control.md). The bar lives over other apps and stays until closed; on systems without a usable tray, closing Home quits the desktop app, while with a tray Home hides and Quit is in its menu.

## Testing

A short local smoke list (from the repository root); full per-area commands and what they cover are in [docs/platform-support.md#testing-map](docs/platform-support.md#testing-map):

```sh
# Offline static/regression checks (Linux & macOS)
bash scripts/check-privacy.sh
bash scripts/check-packaging-offline.sh
bash scripts/check-capture-offline.sh
bash scripts/check-voice-offline.sh
python3 scripts/check-readonly-offline.py     # adds Swift Core harness when a Swift toolchain is available
python3 scripts/check-control-offline.py .
python3 scripts/check-workflows-offline.py .
python3 -m pip install pyyaml && python3 scripts/ci-check-workflows.py
python3 scripts/ci-test-artifacts.py selftest

# macOS 26 / Apple silicon (Swift 6.2+)
swift run OpenfallChecks
bash scripts/check-voice-session.sh
bash scripts/check-readiness.sh               # real UI smoke checks; see docs/DEVELOPMENT.md

# Desktop Linux (canonical entry point; offscreen Qt, provider keys removed, hotkey disabled)
bash desktop/scripts/test.sh -rs
bash desktop/scripts/package-linux.sh
bash desktop/scripts/verify-linux-package.sh

# Desktop Windows (PowerShell)
$env:QT_QPA_PLATFORM="offscreen"; $env:WINDWAKE_DISABLE_HOTKEY="1"; $env:WINDWAKE_TESTING="1"
python -m pytest desktop/tests -q -rs
powershell -ExecutionPolicy Bypass -File desktop\scripts\package-windows.ps1
python scripts/check-ci-checksums.py desktop/dist/windows
```

CI (`.github/workflows/ci.yml`) runs offline checks plus macOS Swift/Swift speech/DMG, Linux desktop tests under `dbus-run-session` + `xvfb-run` + package + smoke test, and Windows desktop tests + PyInstaller package + checksum/archive verification. `deliver` uploads final test artifacts only when **all three** platform jobs succeed; otherwise failure logs are uploaded. `release.yml` remains tag-only macOS publishing. See [docs/next-ci.md](docs/next-ci.md) and [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## Architecture

```mermaid
flowchart LR
    You["Voice or typing"] --> Bar["Request bar"]
    Speech["Local speech transcription\n(on device, audio never uploaded)"] --> Bar
    Bar -->|app, site, web search| Open["Runs locally"]
    Bar -->|multi-step task| Loop["Agent loop"]
    Loop --> Read["Read window controls/text\nAccessibility API only"]
    Read --> Model["Configured AI provider\n(text only, no images)"]
    Model --> Policy["AgentPolicy\nallow · ask · refuse"]
    Policy --> Act["Verified Accessibility steps"]
    Act --> Read
```

Internal Swift module names and paths are intentionally preserved for upgrade compatibility:
- `Sources/OpenfallCore`: loop, policy rules, prompt/context builders, site matching, providers, workspace/privacy/memory/workflows, and request intake (no UI).
- `Sources/Openfall`: SwiftUI app, Accessibility world (`DesktopWorld.swift`, `Desktop.swift`, `ScreenChanges.swift`), browser history reader, capture controllers, voice, controls and workflow bridges.
- `desktop/`: shared Python engine (`windwake_desktop/core/`), native platform adapters (`desktop/windwake_desktop/platform/`), PySide6 Airflow UI (`desktop/windwake_desktop/ui/`), offline/real-adapter tests and packaging scripts. The macOS SwiftUI code is untouched by the desktop tree.

## Build from source

### macOS (Apple silicon, macOS 26 SDK, Swift 6.2+)

```sh
scripts/check-privacy.sh     # offline static privacy & upgrade-identity audit (Linux & macOS)
python3 scripts/check-readonly-offline.py
swift run OpenfallChecks     # offline Swift tests
scripts/setup-signing.sh     # once: creates "Openfall Local Signing" to preserve Accessibility across rebuilds
scripts/build-app.sh         # .build/Windwake.app (executable: Contents/MacOS/Openfall)
scripts/build-dmg.sh         # .build/Windwake-VERSION-arm64.dmg and SHA256SUMS.txt
```

Set `VERSION` for a specific build (for example `VERSION=0.0.2 scripts/build-app.sh && VERSION=0.0.2 scripts/build-dmg.sh`) and `DIST_DIR=dist` on `build-dmg.sh` to collect the DMG and `SHA256SUMS.txt`. `.github/workflows/ci.yml` runs the static/offline checks (including read-only static boundary checks, and the Swift harness on macOS), Swift checks, voice session checks and DMG build on an Apple silicon `macos-26` runner. Pushing a `v*` tag triggers `.github/workflows/release.yml` to build and publish `Windwake-<version>-arm64.dmg` and `SHA256SUMS.txt` (manual `workflow_dispatch` builds `0.0.1-dev` without publishing).

### Windows 11 and Linux desktop

```sh
# Linux: create a venv with system PyGObject + pinned dependencies, then test/run/package
bash desktop/scripts/dev-venv.sh .venv
. .venv/bin/activate
python3 -m windwake_desktop --self-check
bash desktop/scripts/test.sh
bash desktop/scripts/package-linux.sh
bash desktop/scripts/verify-linux-package.sh
desktop/scripts/run-linux.sh

# Windows (PowerShell)
py -3.12 -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r desktop\requirements-dev.txt -r desktop\requirements-windows.txt
$env:PYTHONPATH = "desktop"
.\.venv\Scripts\python.exe -m windwake_desktop --self-check
powershell -ExecutionPolicy Bypass -File desktop\scripts\package-windows.ps1
```

See [desktop/BUILD.md](desktop/BUILD.md) for prerequisites, test tiers, package layouts and manual verification. `--self-check` prints capability JSON without a UI; on headless Linux run it inside a desktop session or `dbus-run-session` so AT-SPI introspection has a session bus.

See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) for development checks, privacy architecture, upgrade identity details, and the macOS release gate, and [docs/platform-support.md](docs/platform-support.md) for the full platform/feature matrix.

## Limits

- macOS app requires Apple silicon and macOS 26; Windows 11 x64 and Linux x64 desktop builds are test-only (not release-published, unsigned/not notarized, and CI runs on a Windows Server 2025 compatible image rather than a Windows 11 client).
- On desktop, observation is Accessibility-only. Apps that expose little or no accessibility tree (games, custom canvases, some Electron/native Wayland apps with toolkit accessibility off) cannot be reliably read or driven; Windwake asks for guidance or stops instead of guessing coordinates. Linux Wayland also lacks native pointer faking and uses user-approved portals for keys/scroll/global hotkey; Windows UIPI blocks input to elevated windows.
- On macOS, Accessibility mode cannot reliably control canvas/game apps either; opt-in Screenshot/Live/Adaptive capture helps only with a vision-capable model, explicit consent and configured redaction. Live capture is task-scoped and bounded (no audio); optional local MP4 replay is capped and never uploaded.
- Desktop voice requires an external `whisper-cli` + ggml model and has no wake phrase, spoken answers, dictation or background listening; macOS speech helpers/models require Apple silicon build prerequisites and explicit model download/import.
- Desktop has no screen capture/replay, Control Center overlay/numbering/grid/dwell/steering/undo/file drops, Watch & Learn/workflows/triggers, personal memory, privacy profiles/read-only/private modes, budgets/routing/GGUF manager or ChatGPT OAuth; see the feature matrix for exact parity.
- Builds are not notarized. Windows installer signing/Linux distribution packaging polish are not configured in CI; Inno Setup is optional and not installed by default in CI, so the zip is the standard Windows test artifact.
- Speech helper (`scripts/build-speech-helper.sh`) requires Apple silicon build prerequisites (`cmake >= 3.20`, Rust/cargo, Xcode CLT) and upstream root `LICENSE` follow-up in `NullKindLabs/afterquill`. Real microphone/TTS/CoreAudio device switching, interactive Windows UI Automation, real Windows speech capture and screen-reader audits on real Windows/Linux hardware remain manual validation gaps.
- Legacy repository URL (`NullKindLabs/openfall`) and internal Swift module/bundle identifiers remain in place pending any separate repository rename.

## License

[MIT](LICENSE) · Copyright © 2026 [NullKindLabs](https://github.com/NullKindLabs)
