# Development notes

How **Windwake** (formerly Openfall) is built, audited and verified. Internal Swift module names and source paths stay `OpenfallCore` / `Openfall` / `OpenfallChecks`, and the upgrade identity stays `app.openfall.desktop`, so existing Accessibility permissions, Keychain entries, `UserDefaults` preferences and saved workflows carry over cleanly.

For user-facing behavior and privacy disclosures, read the [README](../README.md). The numbered sections 0.5–0.18 below are preserved historical prototype notes from before the Windwake rename.

## Preserved upgrade identity

| Surface | Value | Why preserved |
| --- | --- | --- |
| Display / bundle name | `Windwake` (`Windwake.app`, `Windwake-<ver>-arm64.dmg`) | User-facing rename |
| Icon & hero | Highwind Ice (`assets/windwake/icon.svg`, `assets/windwake/icon-template.svg`, `assets/openfall/icon.svg`, `assets/github/hero.svg`) | Original Windwake identity |
| Swift package / targets | `Openfall`, `OpenfallCore`, `OpenfallChecks` | Avoid breaking imports/tests across parallel workstreams |
| `CFBundleExecutable` | `Openfall` | Matches `swift build --product Openfall` |
| `CFBundleIdentifier` | `app.openfall.desktop` | Preserves TCC Accessibility, Keychain service, and `UserDefaults` domain |
| Local signing identity | `Openfall Local Signing` (`scripts/setup-signing.sh`) | Keeps macOS Accessibility permission across rebuilds |
| Saved workflows path | `~/Library/Application Support/Openfall/workflows.json` | Preserves user workflows across upgrades |

## Screen awareness, opt-in capture, replay and privacy (Workstream 6 v2)

Windwake defaults to **Accessibility-only** observation (`ObservationMode.accessibility`) with zero Screen Recording prompt, zero pixel capture, and zero image payloads. Users may explicitly opt in to **Screenshot**, **Live**, or **Adaptive** modes powered by native macOS **ScreenCaptureKit** (`Sources/Openfall/ScreenCaptureService.swift`, `Sources/Openfall/ScreenCaptureController.swift`, `Sources/Openfall/ScreenReplayStore.swift`, `Sources/Openfall/ScreenCaptureViews.swift`).

Core enforcement lives in `Sources/OpenfallCore/ScreenCapture.swift` and `Sources/OpenfallCore/VisualConsent.swift`:
- **Audio & video upload hard locks:** `CapturePolicy.capturesAudio == false`, `CapturePolicy.allowsVideoUpload == false`, `CapturePolicy.allowsUnseenFrameUpload == false`, and `SCStreamConfiguration` sets `capturesAudio = false` / `captureMicrophone = false` while `SCStreamOutput` rejects non-`.screen` buffers.
- **Target selection & exclusions:** supports front task window, user-selected window/app/display, and optional `SCContentSharingPicker`, while always excluding Windwake (`app.openfall.desktop`), `AgentPolicy.blockedApps`, and user-excluded apps/windows.
- **Task-scoped live capture & local change detection:** `FrameChangeDetector` computes pure Swift downscaled grayscale signatures locally with cooldown and idle-frame skipping, storing at most a bounded ring buffer (`BoundedFrameBuffer`, default 2 frames) in memory.
- **Explicit consent & vision gate:** `AuthorizedVisualFrame` has an `internal init` so only `VisualUploadGate.authorize(...)` can mint it after verifying opt-in mode, non-video image MIME, non-sensitive context, exclusions, target approval, freshness/size/dimension bounds, verified `ModelCapabilities.supportsImageInput` (never guessed from model names), and explicit `VisualConsentStore` consent (`.once` consumed atomically, `.task` invalidated on task/model/target change).
- **Optional local replay:** `localReplayRecordingEnabled` defaults to `false`. When explicitly enabled, `SCRecordingOutput` writes H.265 MP4 (no audio) into private `0700`/`0600` directories under `~/Library/Application Support/app.openfall.desktop/replays/` with duration/size caps, deletion controls, and `AVKit` local playback (`ScreenReplayView`).
- **Action policy & teardown:** `AgentPolicy.decide(...)` remains unchanged; visual frames are marked untrusted content. Active capture/recording tears down on Stop, Esc, task end/cancel/error, account disconnect, sensitivity trigger, or `willTerminateNotification`.

### Observation-to-provider payload trace

1. **Observation (`Sources/Openfall/DesktopWorld.swift`, `Sources/Openfall/Desktop.swift`, `Sources/Openfall/ScreenChanges.swift`)**
   - `ScreenReader.read` walks the front window via AX attributes only (`AXUIElementCopyMultipleAttributeValues`), skips `AXMenuBar`, `AXScrollBar`, `AXColumn`, and (when `tabs == false`) other browser tab titles and bookmarks toolbars.
   - Secure controls (`subrole == "AXSecureTextField"` or `role == "AXSecureTextField"`) never have `kAXValueAttribute` read and are never descended into for child text.
   - Outside `AXWebArea`, off-screen elements are skipped; inside `AXWebArea`, off-screen page text is included (disclosed in the README).
   - If a window exposes zero readable text and zero controls (for example, a canvas or game), `ScreenReader.read` emits an explicit `insufficient Accessibility context` notice instructing the model to ask for guidance or stop instead of guessing coordinates.
   - `DesktopWorld.onStatus` emits truthful status strings such as `Reading Finder controls` or `Reading Brave Browser page text and controls` so UI surfaces can reflect actual observation scope.
   - `DesktopWorld.target(_:on:)` re-verifies owner PID, AX role, non-secure status, enabled state, and title/description/placeholder label before clicking or typing, and `front(_:)` re-verifies `AXIsProcessTrusted()` and matching app/screen state.
   - `DesktopWorld.click(_:in:)` and `scroll(_:in:)` refuse zero-sized AX geometry before posting events.
   - `Desktop.hasWindow(_:)` uses `CGWindowListCopyWindowInfo` strictly for `kCGWindowOwnerPID` and `kCGWindowLayer` metadata (never `kCGWindowName`, never pixel capture).
   - `ScreenChanges` listens to `AXObserver` notifications as timestamps/counts only; the callback discards the element and payload.
2. **Rendering (`Sources/OpenfallCore/AgentTypes.swift`)**
   - `ScreenState.rendered` strips password field values, labels them `(password, off limits)`, and stays within `18_000` characters (`inView` windowing emits `(more above, scroll up to see it)` / `(more below, scroll to see it)` when a page exceeds the cap).
3. **Browser history (`Sources/Openfall/BrowserHistory.swift`, `Sources/OpenfallCore/SiteBook.swift`)**
   - SQLite history files are opened in place with `SQLITE_OPEN_READONLY` and `mode=ro&immutable=1`.
   - `SiteBook` excludes URLs with queries and acting paths (`logout`, `oauth`, `callback`, etc.).
   - `AgentPrompt.sitesText` emits only `origin + path` and a cleaned title — never query strings or fragments.
4. **Prompt and planner (`Sources/OpenfallCore/AgentLoop.swift`, `Sources/OpenfallCore/Planner.swift`)**
   - `AgentPrompt.user` wraps observed content inside `SCREEN of <app> … (end of SCREEN)`, marked untrusted in `AgentPrompt.system`.
   - Ungranted apps are redacted to `(hidden: this app is not part of the task; open the app you need)`.
   - `Context` / `Planner.request` carry text JSON only (`model`, `reasoning_effort`, `max_tokens`, `messages`) — no screenshot, image, audio, or video fields.
5. **Policy (`Sources/OpenfallCore/AgentPolicy.swift`, `Sources/OpenfallCore/Approvals.swift`)**
   - Enforces hard refusals for blocked apps, password fields, non-HTTP(S) schemes, public unencrypted HTTP, and (with everyday popups off) non-matching URLs with queries.

### Verification scripts

- **Static audit (Linux & macOS):** `scripts/check-privacy.sh` enforces that ScreenCaptureKit stays isolated in `ScreenCaptureService.swift` / `ScreenCaptureController.swift`, `capturesAudio = false` / `captureMicrophone = false` / `outputType == .screen` / `CGPreflightScreenCaptureAccess()` guards stay intact, `ObservationMode.accessibility` and `localReplayRecordingEnabled = false` stay default, `AuthorizedVisualFrame` stays module-internal behind `VisualUploadGate`, no media payload tokens leak into text-only core files, `NSScreenCaptureUsageDescription` is declared/verified in `build-app.sh` and `build-dmg.sh`, upgrade identity (`app.openfall.desktop`, `Openfall`, `Openfall Local Signing`) stays preserved, and README/`Info.plist` disclosures stay truthful.
- **Offline capture check (Linux & macOS):** `scripts/check-capture-offline.sh` runs offline behavioral checks covering defaults, exclusions, change detection, bounded ring buffers, consent/vision/video upload gate rules, replay path validation/pruning, and multimodal payload shape invariants.
- **Swift fixture tests (`Tests/OpenfallCoreTests/PrivacyTests.swift`, `Tests/OpenfallCoreTests/ScreenCaptureTests.swift`):** registered in `Tests/OpenfallCoreTests/main.swift` for Apple silicon macOS runs.

## Build and launch

Use Swift 6.2 or later and the macOS 26 SDK on Apple silicon.

```sh
scripts/check-privacy.sh
swift run OpenfallChecks
scripts/build-app.sh
open .build/Windwake.app
```

`scripts/build-app.sh` builds `swift build -c release --product Openfall` (or debug with `WINDWAKE_CONFIG=debug` / legacy `OPENFALL_CONFIG=debug`), stages `.build/Windwake.app` with executable `Contents/MacOS/Openfall`, generates `Contents/Resources/AppIcon.icns` via `scripts/generate-icon.swift`, stages and verifies the pinned transcription-only Afterquill + Parakeet speech bundle at `Contents/Resources/speech/` (via `WINDWAKE_SPEECH_DIR` cache reuse or `scripts/build-speech-helper.sh` + `scripts/verify-speech-bundle.sh --require-parakeet`; `SKIP_SPEECH_BUNDLE=1` allowed only for non-voice dev builds), signs nested helper binaries inside-out before signing the app with `Openfall Local Signing` if present, and writes `Info.plist` with `CFBundleDisplayName` / `CFBundleName` set to `Windwake`, preserved `CFBundleIdentifier` `app.openfall.desktop`, truthful `NSMicrophoneUsageDescription`, and truthful `NSScreenCaptureUsageDescription` for opt-in ScreenCaptureKit modes.

### Bundled Parakeet runtime contract & limitations

- **Default runtime:** `parakeet-cli` built from pinned `mudler/parakeet.cpp` `v0.6.1` (`5c9b0fbbd8e611d88e47d7e1ebae9bca9b447e8f`, SHA-256 `a6544898a6721a9ab54a8af37362cb9a79a8b50feaf16a597091790a8874debe`) and pinned `ggml-org/ggml` (`e705c5fed490514458bdd2eaddc43bd098fcce9b`, SHA-256 `77eacb7cc20c2e47ffbaa5a69fe6f9fd9da0bea2a6431b7fae1a8283cb2c4e43`), MIT licensed (`dr_wav.h` MIT-0 / Public Domain), static with embedded Metal shaders on macOS arm64 (`-DPARAKEET_BUILD_SERVER=OFF -DPARAKEET_WITH_CED=OFF -DPARAKEET_WITH_VOICEDETECT=OFF -DGGML_NATIVE=OFF -DGGML_BACKEND_DL=OFF -DGGML_OPENMP=OFF -DGGML_METAL_EMBED_LIBRARY=ON`). `parakeet-server` is never built and is explicitly rejected by `scripts/verify-speech-bundle.sh`.
- **Supported format (bundled):** Parakeet **GGUF (`.gguf`)** v2/v3 files whose `general.architecture` identifies a Parakeet/NeMo/FastConformer/Conformer/TDT speech model (e.g. `parakeet`, as written by `parakeet.cpp/scripts/convert_parakeet_to_gguf.py`). Weights are never bundled; user-supplied models retain their upstream licenses (e.g. CC-BY-4.0 or NVIDIA Open Model License).
- **CLI contract:** `parakeet-cli transcribe --model <path> --input <16kHz-mono.wav> --threads <N> --json` emits JSON `{"text":"...","frame_sec":...,"words":[...],"tokens":[...]}` on `stdout` and diagnostics on `stderr`. Executed with stripped environment (`env -i` / `PATH`, `LC_ALL`, `HOME`, `TMPDIR`) inside `sandbox-exec -p '(version 1)(allow default)(deny network*)'` on macOS (or `bwrap --unshare-net` on Linux).
- **Whisper unchanged:** `hewn`, `whisper-cli`, and `hewn-whisper-helper` remain pinned and bundled unchanged; `whisper-small-q5_1` remains the default curated Whisper model.
- **Limitations:**
  - Parakeet **ONNX** (`sherpa-onnx-offline`) and Parakeet **CoreML** (`.mlmodelc`, `parakeet-coreml-cli`) are detected and validated in Settings, but are **not** bundled by default in v0.0.4 (they show `Runtime missing` unless optionally staged with `--parakeet-onnx-bin` / `--parakeet-coreml-bin`). `sherpa-onnx` v2.0.4 static builds unconditionally link `@loader_path` `LC_RPATH` entries and require a much larger static `onnxruntime` archive.
  - `parakeet-cli --json` v0.6.1 does not forward `--lang` or output a detected language field; when `language` is `auto`, transcripts are flagged uncertain for review before acting.
  - `parakeet-cli --help` prints usage to `stderr` and exits `2`; `parakeet-cli --version` prints `parakeet-cli 0.6.1` and exits `0`.
  - Release builds enforce `--require-parakeet` in `build-app.sh`, `build-dmg.sh`, `.github/workflows/ci.yml`, and `.github/workflows/release.yml`, and both workflows run `scripts/check-speech-bundle-smoke.sh --require-parakeet` on the staged `.app` speech bundle.

### Offline readiness, layout and DMG packaging

```sh
scripts/check-readiness.sh               # privacy audit + OpenfallChecks + debug UI smoke checks
scripts/check-layout.sh /abs/out/folder  # temporary harness rendering idle + Calculator preview at 500/800 pt
scripts/build-dmg.sh                     # .build/Windwake-VERSION-arm64.dmg and SHA256SUMS.txt
```

- `scripts/check-readiness.sh` runs `00-check-privacy`, `01-openfall-checks`, `02-build-openfall`, then `--check-intake`, `--sample-calculator --check-percentage`, `--check-sequence`, `--check-batch`, `--check-search`, `--check-search-plan`, `--check-workflows`, `--check-cancel`, `--check-agent-ui`, and `--check-bar`. It strips provider keys before running and stores logs under `.build/readiness/`. Note: UI checks launch/activate real Safari and Calculator in an isolated session; the wake-word fixture stays `"Hey Openfall"` until `WakePhrase`/`BarTests`/`BarSmoke` migrate to `"Hey Windwake"`.
- `scripts/check-layout.sh` builds a temporary copy under `${TMPDIR:-/tmp}/windwake-layout.XXXXXX` and matches either `Windwake` or `Openfall` window titles during transition. It imports `ScreenCaptureKit` **only inside that temporary test harness** (falling back to `layer.render(in:)`), never in the shipped app.
- `scripts/build-dmg.sh` verifies release-only binary (no `--check-agent-ui`), `codesign --verify --deep --strict`, `scripts/verify-speech-bundle.sh --expected-arch arm64 --require-parakeet` inside the mounted DMG (unless `ALLOW_MISSING_SPEECH_BUNDLE=1`, never set in release CI), `arm64`-only via `lipo -archs`, preserved `CFBundleIdentifier` (`app.openfall.desktop`) and `CFBundleExecutable` (`Openfall`), `CFBundleName`/`CFBundleDisplayName` (`Windwake`), required `NSScreenCaptureUsageDescription`, non-empty `AppIcon.icns`, mounted `/Applications` symlink, read-only mount, and `SHA256SUMS.txt`.

## Release gate checklist (macOS 26, Apple silicon)

Before tagging or publishing a Windwake release:

1. Run on Apple silicon with macOS 26 SDK and Swift 6.2+: `scripts/check-privacy.sh`, `swift run OpenfallChecks` (including `PrivacyTests().all()`), `scripts/check-readiness.sh`, `scripts/check-layout.sh`, `scripts/check-voice.sh`, and `scripts/check-voice-session.sh`.
2. Build `.build/Windwake.app` and `Windwake-<version>-arm64.dmg` with `scripts/build-app.sh` and `scripts/build-dmg.sh`; verify signatures (including any bundled speech helper signed inside-out), `AppIcon.icns` in Dock/menu bar/DMG/About, and `SHA256SUMS.txt`.
3. Capture real macOS screenshots (launch, listening, acting, approval, error, done, light & dark) via `HomeSmoke` / `check-layout.sh` and regenerate `assets/openfall/icon.png` with `scripts/generate-icon.swift --preview`. Never substitute HTML mockups for real screenshots.
4. Test both a **clean install** and an **upgrade over Openfall v0.0.2** (verify TCC Accessibility, Keychain key, `UserDefaults`, and `workflows.json`).
5. Exercise a native window, browser, canvas app with no AX tree, denied Accessibility permission, and a changed target; verify no Screen Recording prompt and no image payload leaves the Mac.
6. Record an explicit regression report and unresolved platform/account limitations before release.

---

## Historical prototype notes (Openfall 0.5–0.18)

The notes below preserve the original Openfall design history prior to the Windwake rename.

### Try it without a key

Enter `open Calculator`, preview, then approve. Openfall can also open Finder, Safari, Notes and TextEdit. For other actions, enable Openfall under System Settings → Privacy & Security → Accessibility, then select a running app with a window.

- Safari supports `new tab`, `find` and `reload`.
- Try `scroll down` and `scroll up`. Scroll delivery depends on the app and pointer location.
- Use `click Save` for an exact button label. The same unique button must still be available at approval. Review potentially destructive actions carefully.

### Guided local sequences in 0.6

Preview a command such as `open Safari then open Calculator` to get a compact checklist of 2–5 steps. Separate steps with explicit `then` or `and then`; an optional comma before the connector is allowed, and matching is case-insensitive. Sequences support `open`, `search`, `shortcut` and `scroll` steps, never clicks. Shortcuts require Safari for the simulated target at that step; opening an app changes the target for later steps, and a search changes the simulated target to Safari.

The checklist shows completed, current and upcoming steps with an approval button for the current step only. A step advances only after `Desktop.perform` succeeds; then the target and process are refreshed and Openfall comes forward for the next approval. Completed steps cannot be replayed, and Reset clears the sequence. Malformed or unsupported sequences are rejected before any step runs. Single-step commands and single-action AI suggestions keep their existing behavior.

Run `swift run Openfall --check-sequence` in a debug build to preview `open Safari then open Calculator`, approve each step separately, verify no second action runs early, check history and Calculator visibility, and reset.

### Speed and one bar, after 0.0.1

**Starting.** What a request is decides how long it waits: apps and known sites start at once, web searches and unknown addresses after 0.45 s, tasks after 0.65 s, and an unfinished sentence after 1.3 s (`BarRoute.delay`). A phrase ends after 0.35 s of quiet while the bar waits for a request, 0.5 s during a task and 0.8 s for an answer. "And search for…" within 8 seconds joins the request before it. *Wait longer before starting* in Settings brings the long pauses back.

**Looking.** `ScreenChanges` listens for the changes an app announces, so `DesktopWorld.observe` goes on when the window has settled instead of after a fixed time. The old times are now the longest it waits. Apps that announce nothing are read twice, as before. Only the visible rows of long tables are read.

**Thinking.** The model may answer with up to five steps, `{"steps":[…]}`, of clicking, typing and pressing. Each one passes `AgentPolicy`, the popups and the attempt limit on its own, just before it happens, on the screen as it is then. The rest of a plan is dropped when the controls change, a step fails or you decline one. The connection to the provider is opened when the bar opens and is kept.

**Computing.** `ScreenState.rendered` is one pass over the page and runs once for each look. `SiteBook` compares words as bytes and remembers the last request. The history is not sorted again when no browser has written to its file. Nothing polls: permissions are looked at when macOS or the app says so.

**The bar is the task.** Steps, questions and the answer show in the bar you asked from; the card in the corner is only for tasks started elsewhere. Your words are set in New York, Openfall's in San Francisco, and color means state only (`Look.swift`). Settings are the standard window, ⌘,.

`Tests/OpenfallCoreTests/SpeedTests.swift` compares the new page text and word matching with the old code on random input. `Openfall --home-pictures FOLDER` draws the window, the settings and the bar in every state, light and dark.

### Home window, popups off and a DMG in 0.18

**Install:** `scripts/build-app.sh && scripts/build-dmg.sh` makes `.build/Openfall-VERSION-arm64.dmg` and `.build/SHA256SUMS.txt`. Open it and drag Openfall to Applications. It is signed with your local identity and not notarized, so other Macs will refuse it at first. Voice needs Hex in Applications.

**Home** has the microphone, a text field and the state of the running task. When a request starts working in another app, the floating bar takes over. **Activity** lists the requests of this session, in memory only.

**Provider:** choose OpenCode Go or Console, test the connection, and press Save to keep the key in your Keychain. Without Save the key lasts until Openfall quits.

**Popups are off by default.** A task opens and reads the apps and sites it needs without asking, so their visible text goes to your AI provider. Two switches under Permissions:

- *Ask before each new app or site* (off) brings back a question for every new app, unusual step and address.
- *Ask before something serious* (on) asks before anything that may spend money, and before sending, deleting or running something the request did not ask for. "Reply to Sam" may press Send; "read my mail" may not.

Password fields, password managers, terminals, System Settings, and unencrypted public sites stay refused in every setting. With popups off, addresses with a query are refused too, because text from a page could leave the Mac inside one. A page can still mislead the model, so keep the second switch on.

In a debug build, `--home-task "SITE|TASK" --key-stdin` runs the real window, screen and model.

### Always-on bar and your own sites in 0.17

**The bar stays.** Once opened it stays on screen and listens from one request to the next. It closes when you say "close" (or "close Openfall", "that's all"), press its × or ⌥Space, or press Esc with no request in it. Esc with a request drops only that request. After a request starts, the keyboard goes back to your app. Drag the bar to where you want it. The microphone button silences it until you click it again. While the microphone is on, anything said near it that sounds like a request is started after the short countdown, so silence it before talking to someone.

**The window only hides.** Closing it leaves Openfall running, with a menu bar item for the bar, the window and Quit.

**Your own sites.** "Open my CI dashboard" is matched on this Mac against the page titles and addresses in your browser history (Brave, Chrome, Edge, Vivaldi, Arc, Firefox, Zen), and a clear match opens at once without AI. History files are read in place, read-only, and nothing is stored. For a longer task the matched page, or up to five close ones when none is clear, goes to your AI provider as title and address without query or fragment. Switch it off in Settings with **Find my sites in the browser history**. Plain `http` is allowed only for these sites and for addresses on your own network; the latter ask first unless you named them.

**Faster, with fewer wrong steps.** Table contents are no longer read once per column, a field that already has text is really replaced, and pages with live numbers no longer cost a five-second wait. Buttons such as Run, Trigger, Retry and Stop now ask first.

In a debug build, `Openfall --find-sites "open my dashboard|open jira"` prints what your history gives, and `--check-hotkey --site "open my dashboard"` tries the bar on the real screen.

### Request bar and hands-free voice in 0.16

**⌥Space** opens a bar over any app, full-screen ones included, and starts listening. Speak, or just type; typing switches the microphone off. Pausing is fine: words said after a pause are added to the request, and an unfinished one such as "open…" waits for the rest. A complete request is shown for 1.3 seconds before it starts: keep talking to add to it, Esc or "never mind" cancels it, and typing changes it. When the agent of a spoken task asks a question, the answer can be spoken too. Opening apps and web searches run at once, everything else goes to the agent, and its card stays in the corner of the screen. "This page" or "here" lets the task read the app in front.

**Listen for "Hey Openfall"** in Settings is off by default. It keeps the microphone on while Openfall runs. Each phrase is transcribed on this Mac by Hex, and anything that does not start with the name is thrown away. While a task runs, saying "stop" ends it. A spoken "yes" never approves a step.

The agent gets the whole page in compact form, centered on what is in view when the page is very long. Titles of other tabs and the bookmarks bar are left out unless the request mentions tabs or bookmarks.

### Agent loop in 0.15

Requests that are not one instant local command go to the agent when you press **Run**. It reads the front window through Accessibility, asks DeepSeek for one step, checks that step in code, performs it, reads the window again, and repeats until it can answer. It stops after 30 steps, after repeated failures, or when you press Esc or Stop. While it works, a small card stays in the corner over every Space and full-screen app.

- **Apps:** any app found in Applications can be opened. An app you name in the request ("in Brave", "open Notes") can be read and used for that task. With popups on, any other app needs your OK first.
- **What is sent:** the request, the step history and the visible text and control names of allowed apps go to your OpenCode provider. This includes the parts of a web page that are out of view. Password values are never read.
- **What asks when popups are on:** sending, submitting, buying, deleting, signing in, installing, saving, unnamed controls, Return, web addresses that are neither named by you nor among your own sites, and web searches or web text that use words not in your request.
- **Off limits:** terminals, password managers, System Settings and password fields.
- **Untrusted screens:** text on a page can mislead the model, so these rules live in `AgentPolicy`, not in the prompt. They are a guard against mistakes, not a sandbox.

The agent needs Accessibility permission. Run `scripts/setup-signing.sh` once to create a local signing identity in your keychain; without it, macOS asks for that permission again after every rebuild. `OPENFALL_CONFIG=debug scripts/build-app.sh` installs a build with the self-tests; replace it with a normal build afterwards.

Checks: `swift run OpenfallChecks` (offline), `swift run OpenfallChecks --live-agent < keyfile` (real model, simulated Mac, uses subscription), and in a debug build `Openfall --check-agent` (real TextEdit, no model) and `Openfall --read-app "Brave Browser"` (tree shape, counts and timing only) and `Openfall --check-screen "TASK" --key-stdin` (real screen and model; declines every question except apple.com addresses). Start these with `open`, so that macOS applies Openfall's own permission.

### AI suggestions and plans in 0.7

Use Plan with AI to ask DeepSeek for either one next action or a short sequence. The data prepared for the provider is shown for review before Send; no request is sent until Send, and Reset clears the task. Plan with AI never sends screenshots.

AI sequences must contain 2–5 steps and may use `open` for the allowed apps, `search`, Safari `shortcut` actions and `scroll`. Clicks, `ask` and `done` are not accepted inside a sequence, and shortcuts require Safari as the target at that step. A search query from an AI suggestion or AI sequence must be a case-insensitive substring of your goal, at most 256 characters, with no newlines, control characters or bidi formatting, and must not come from app names, button labels or history. Malformed, mixed, ambiguous or unsupported replies are rejected before anything runs. AI sequences use the same checklist: each step requires its own approval, opening an app changes the target for later steps, completed steps cannot be replayed, and Reset clears the plan.

Run `swift run Openfall --check-ai-sequence --key-stdin` in a debug build with a Go key on standard input. This live Go smoke test sends a synthetic prompt, approves each step separately, and verifies that Safari then Calculator open in order. It consumes subscription usage.

### Launch-only batches in 0.8

After previewing a local or AI sequence, you can optionally choose Run remaining steps to launch the remaining apps without approving each one. This option appears only when at least 2 launches remain, and every remaining step must be an `open` action. Search, shortcut and scroll steps require separate manual approval with Approve and run once; launch batching is unavailable while a search step is pending, and searches never run in a batch.

Batch launches run one at a time with a 2-second gap. Stop cancels the pending launch, but it does not undo launches that already happened; remaining steps can still be approved individually. No step runs until you choose Run remaining steps.

Run `swift run Openfall --check-batch` in a debug build to preview `open Safari then open Calculator`, stop during the 2-second gap, approve the remaining Calculator step, reset, then verify an uninterrupted batch.

### Single manual web searches in 0.9

Preview a single manual search such as `search for C++ & Swift`, `google SwiftUI` or `search the web for Swift`. Queries can be at most 256 characters. Approval builds a fixed Google HTTPS search URL and opens it explicitly in Safari through `NSWorkspace`, without AppleScript, simulated keyboard events or page scripts. Single manual searches remain available, and 0.10 adds search steps to local and AI checklists below. An AI suggestion may propose search only when its query is a case-insensitive substring of your goal and does not come from app names, button labels or history; other search suggestions are rejected.

The query is placed in the Google URL, so Google receives it when Safari opens the page. Approving a search makes no other network request from Openfall, and no search runs before you approve it. Avoid searching sensitive text.

Run `swift run Openfall --check-search` in a debug build to preview and approve a single search without opening Safari: Openfall records the constructed URL in `Desktop.testSearchURL` and returns. This dry-run hook is not included in release builds.

### Local and AI checklist searches in 0.10

Local and AI sequences of 2–5 steps can include search steps alongside `open`, `shortcut` and `scroll`. Local checklists use the same search commands as single actions, such as `open Safari then google SwiftUI then reload` or `search for C++ & Swift then scroll down`. For an AI checklist, the query must be a case-insensitive substring of your goal and must not come from app names, button labels or history. Empty queries, queries longer than 256 characters and queries containing newlines, control characters or bidi formatting are rejected.

Each search step in a local or AI checklist requires its own separate manual approval with Approve and run once. Search steps never run through Run remaining steps or a launch-only batch, and launch batching is unavailable while a search step is pending. A search step changes the simulated target to Safari, so later Safari shortcuts are allowed until another `open` step changes the target. Completed search steps record redacted history without the query text.

Run `swift run Openfall --check-search-plan` in a debug build to preview a mixed checklist dry run: it opens Safari and Calculator but intercepts the Google query in `Desktop.testSearchURL` instead of loading it. This dry-run hook is not included in release builds.

### Saved workflows in 0.11

You can save a previewed local or AI checklist as a named workflow, but only before its first approval. A checklist that has started running cannot be saved as a workflow. Saved workflows keep the name, target and validated steps, including search queries, in the local file `~/Library/Application Support/Openfall/workflows.json`. Search queries saved in a workflow are stored there in plain text, so avoid saving sensitive queries.

Loading a saved workflow restores its target and checklist at step zero. Loading never runs a step automatically: each step still needs its own approval, and any single approval still runs once only. Delete asks for confirmation before removing the workflow from the list and the local file. Deleting a workflow does not undo actions that already ran.

Run `swift run Openfall --check-workflows` in a debug build to test the saved-workflow flow with an isolated temporary store: preview `open Safari then open Calculator`, save it, clear and reload the list, load it, approve Safari only and confirm nothing else dispatches, reset and load again at a fresh index, then delete and reload to confirm the list is empty. The check does not touch real workflow files.

### Pre-voice command intake in 0.12

Openfall 0.12 prepares the command boundary for a future speech-to-text source, but no microphone access, audio capture, speech recognition or spoken commands are implemented. Input is still typed.

Typed conversational aliases normalize to the same preview: `Could you please launch Safari?` previews opening Safari, and `Please open Safari, then launch Calculator.` previews the two-step checklist. None of these run until you approve them in Openfall.

The debug check `--check-intake` simulates streaming transcripts with partial drafts and final results. Drafts are display-only and never preview or run an action. Only a final transcript can produce a preview, and duplicate or late events for the same utterance ID are ignored so a repeated final cannot preview or dispatch a step twice. A final transcript never runs anything automatically; the command stays preview-only until you approve it.

Spoken approval is never accepted. Phrases such as `yes`, `approve`, `confirm`, `send`, `go ahead` and `run remaining steps` are blocked and cannot approve an action; approve actions directly in Openfall. While Openfall is focused, Stop or Escape cancels an active launch batch wait or an in-flight AI request. Stopping a batch does not undo a launch that already happened, and a canceled AI request approves or runs nothing. Run `swift run Openfall --check-cancel` in a debug build to exercise Cancel with a synthetic key and a delayed local planner fixture; it makes no network request and confirms a late response cannot overwrite the next preview or run anything.

### Voice command preview in 0.13

Openfall 0.13 adds voice command preview on macOS 26 in English. Choose Record, speak a command, then choose Finish to transcribe or Cancel to discard the recording. Recording stops automatically after 30 seconds. Audio is written to a local temporary WAV file and transcribed on this Mac through `/Applications/Hex.app/Contents/MacOS/hex transcribe`.

Two local transcription models are available: Whisper large-v3-turbo, the default, and Parakeet Unified English. Openfall runs `hex transcribe --model whisper_large_v3_turbo --language en` or `hex transcribe --model parakeet_unified_en --language en`; the chosen model must be installed in Hex. No audio is sent to the cloud.

The transcript is preview only: it can fill the command preview, but nothing runs until you approve the action in Openfall. Spoken approval is still never accepted, and there is no wake word or always-listening mode.

Run `scripts/check-voice.sh` to synthesize `Open Calculator` with `say` into a WAV file, build the debug executable and run `.build/debug/Openfall --check-voice <path>`. If both Whisper large-v3-turbo and Parakeet Unified English are installed in Hex, it also runs `.build/debug/Openfall --check-voice <path> --parakeet`. The script uses a local synthetic WAV and needs Hex installed at `/Applications/Hex.app`.

### Command palette and Linear styling in 0.14

Openfall 0.14 turns the main window into a Raycast-style command palette with Linear-inspired dark surfaces, typography and spacing, following the Linear notes in VoltAgent's [awesome-design-md](https://github.com/VoltAgent/awesome-design-md) collection.

The settings gear holds the provider controls, the reported token counter, the local transcription model and the Accessibility button. Saved workflows open in a popover. The mic, Finish, Cancel and Reset controls appear only when the current state allows them, and Preview shows the prepared action or checklist before anything runs.

## Optional hosted planning

Expand the provider row to enter a session key and test the connection with a synthetic Swift editor task. This sends one request without reading the screen. The default provider is OpenCode Go for coding workflows. Console uses paid credits and must be selected manually. Openfall never switches providers on failure. Go can still draw on your balance if you enabled that option in OpenCode.

Other requests show the data prepared for the selected provider. Review the goal, app, up to 60 button labels from the first 300 accessibility nodes and up to eight recent actions. They can include sensitive text. No screenshots are sent. The executable also accepts OPENCODE_API_KEY or --key-stdin with a key piped to standard input. Only Test connection and Send initiate network requests. Reset clears task state and keeps the session key. Quit to clear it.

Openfall requests deepseek-v4.1-flash with max reasoning effort and an output limit of 2,048 tokens. It has no automatic fallback. The counter sums reported usage from successfully decoded responses and is not a billing ledger. The Go endpoint has been tested with a synthetic editor task.

Outside an explicit launch-only batch, this build has no autonomous loop, text entry, visual grounding or automatic completion verification.

## Percentage calculations in 0.5

Preview `What is 12.5% of 8,500?` for a local decimal result. Add `Open Calculator` as a second sentence to get a separate launch approval. Openfall retains the answer and leaves the Calculator display untouched. Copy result changes the clipboard only when clicked.

Run `swift run Openfall --sample-calculator --check-percentage` on a logged-in Mac to drive Preview and Approve in the debug window and verify Calculator comes forward. Adding `--live-planner --key-stdin` with a Go key on standard input forces a live test with the fixed sample and empty screen context. It consumes subscription usage. Test clicks are excluded from release builds.