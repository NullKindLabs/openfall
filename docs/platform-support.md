# Windwake platform support, limits and test map

This page is the cross-platform reference for what Windwake actually does on
**macOS 26 Apple silicon**, **Windows 11 x64** and **Linux x64**, what each
platform deliberately does not do, and how to verify each area. The macOS app
lives in `Sources/` / `Tests/` (SwiftUI, Swift 6.2); the Windows/Linux desktop
app lives in `desktop/` (Python 3.11+ engine, native adapters and PySide6 UI).
User-facing install and setup instructions are in the [root README](../README.md),
[desktop/README.md](../desktop/README.md) and [desktop/BUILD.md](../desktop/BUILD.md).

## Support status

| | macOS | Windows 11 | Linux |
| --- | --- | --- | --- |
| App | `Windwake.app` (`Sources/Openfall`) | `desktop/` Python + PySide6 | `desktop/` Python + PySide6 |
| Architecture | Apple silicon (`arm64`) | `x64` | `x64` |
| Minimum | macOS 26, Swift 6.2 / Xcode 26 SDK | Windows 11 compatible; CI runs on `windows-2025` (Windows Server 2025 image, not a Windows 11 client) | Ubuntu 24.04 CI; X11 or Wayland desktop session |
| Release channel | Official `v*` tag workflow builds an unsigned (not notarized) DMG | **Test builds only** from PR/manual CI artifacts (unsigned zip; optional Inno Setup installer) | **Test builds only** from PR/manual CI artifacts (tarball and optional `.deb`) |
| Status | Full feature set, subject to the limits below | Core assistant subset; interactive hardware validation still needed | Core assistant subset; interactive hardware validation still needed |

Neither Windows nor Linux is published by `release.yml` yet: `.github/workflows/ci.yml`
produces non-publishing test artifacts gated on all three platform jobs succeeding.
Builds are unsigned/not notarized unless a local signing identity is configured on macOS.

## Feature matrix

Legend: **Yes** = implemented and covered by offline/CI tests; **Partial** = implemented with the stated limit;
**No** = not implemented on that platform.

| Area | macOS | Windows 11 / Linux desktop |
| --- | --- | --- |
| **Tasks** — local commands (apps, known sites, web search, exact percentage math) | Yes | Yes (installed apps, fixed Google web search, exact percentage arithmetic, browser-history “Open my …”) |
| **Tasks** — step-by-step agent loop, max 30 steps, visible progress, approvals, questions, pause/resume, stop/Esc | Yes | Yes (up to 5 same-screen click/type/press steps per model reply; pause/resume/stop; spoken “stop”/“never mind”) |
| **Tasks** — in-memory session history | Yes | Yes (cleared on quit; Run again / Clear; saved macOS workflows are not read) |
| **Tasks** — workspace dashboard / queued tasks | Yes | No |
| **Controls** — Accessibility-tree observation and verified actions | Yes | Yes (macOS Accessibility; Linux AT-SPI; Windows UI Automation) |
| **Controls** — Control Center: numbered controls, grid, dwell click, voice commands, pointer takeover, guarded pointer gestures, pacing, background preference | Yes | No |
| **Controls** — pause/steer/undo (verified text/scroll/checkbox/window undo) | Yes | No steering/undo (pause/resume/stop only) |
| **Controls** — file copy/move via Finder | Yes (explicit user-started, single regular file, always confirmed, no synthetic drag, no rollback claim) | No |
| **Teaching** — Watch & Learn semantic recorder | Yes (single consented app; semantic AX events; sensitive fields skipped; typed text becomes empty required parameters) | No |
| **Teaching** — saved workflows, quicklinks/aliases, import/export review, automation runner | Yes | No |
| **Triggers** — schedule/time, app launch, clipboard change, file/folder, calendar, notifications | Yes (all opt-in where applicable; see limits) | No |
| **Providers** — local loopback OpenAI-compatible servers | Yes (Ollama, LM Studio, llama.cpp, MLX, local OpenAI-compatible; loopback only) | Yes (local OpenAI-compatible loopback only; e.g. Ollama/llama.cpp) |
| **Providers** — cloud | Yes (OpenCode Go/Console, Sign in with ChatGPT, OpenAI API, Anthropic, Gemini, OpenRouter, Groq, Mistral, DeepSeek, custom endpoint) | Yes (OpenCode Go, OpenCode Console, HTTPS OpenAI-compatible cloud; no ChatGPT OAuth/Responses API) |
| **Providers** — routing, local-only/hybrid egress, budgets, authorized fallback, GGUF manager/hardware hints | Yes | No (explicit provider/model choice only; no automatic fallback; no streaming; proxy env vars not applied) |
| **Voice** — local transcription | Yes (bundled pinned transcription-only Afterquill helpers; models downloaded/imported only on explicit action) | Yes, external `whisper-cli` + ggml model; no model/binary bundled or downloaded |
| **Voice** — wake phrase / hands-free / dictation / custom aliases / spoken responses / language | Yes (wake off by default; “Hey Windwake” + legacy “Hey Openfall” + custom aliases; push-to-talk/hands-free; dictation with secure-field guard; local spoken responses; Hinglish/regional mapping; performance/battery controls) | No wake phrase, spoken responses, contextual dictation or custom aliases; explicit listen + preview only |
| **Memory** — opt-in local personal memory | Yes (user-edited/imported entries, expiry, secret rejection, private mode disables read/write, prune/export/wipe) | No (session history in memory only; preferences/catalog cache are non-secret local files) |
| **Privacy** — browser history matching | Yes (read-only in place) | Yes (read-only in place; Chromium-family + Firefox) |
| **Privacy** — permission profiles, read-only/private modes, outgoing previews, network metadata, wipe, emergency stop | Yes | No profiles/read-only/private modes/outgoing preview/wipe; approvals, blocked apps/URLs, keyring and secret redaction remain |
| **Privacy** — opt-in screen capture (Screenshot/Live/Adaptive), local redacted replay, visual consent | Yes (ScreenCaptureKit; Accessibility-only default; no audio/video upload) | No (Accessibility-tree observation only; no screenshots, image payloads or recording) |
| **Performance** — adaptive capture sampling, battery/thermal throttling | Yes | No capture pipeline; reduce-motion switch, no background polling, bounded speech session |
| **Accessibility** — accessible controls / keyboard / screen-reader support | Yes (Accessibility API, VoiceOver labels/announcements, high-contrast overlay, keyboard controls) | Partial (native AT-SPI/UIA trees and keyboard shortcuts; Qt accessible names/descriptions; no visual verification or screen-reader audit on real hardware yet) |

## Topic limits (read before relying on a feature)

### Tasks

- **macOS:** Requests that are not instant local commands go through the agent
  loop (observe → one model JSON step or up to five click/type/press steps →
  policy in code → act → observe). It stops after 30 steps, repeated no-effect
  steps, four failures/declines, `Esc`, Stop or “stop”. Password fields,
  password managers, terminals, System Settings and other blocked apps are
  off limits. Approvals and questions stay in the shared bar/card. The
  Workspace dashboard shows queued/session tasks and estimated usage, not a
  billing ledger.
- **Windows/Linux:** Same core loop and limits ported in `desktop/`, with a
  maximum of 30 steps and the same failure/duplicate guards. There is no shell
  or arbitrary command step. Local commands work without any provider. Session
  history is in memory only (cleared on quit); saved macOS workflows are not
  read or written. There is no Workspace dashboard.
- **All platforms:** A model can still be misled by untrusted page/app text.
  Approvals and `AgentPolicy`/`desktop/core/policy.py` are guards against
  mistakes, **not a sandbox**. Watch what the agent does.

### Controls

- **macOS:** Control Center is user-started and adds numbered controls, an
  A–L/1–10 grid, off-by-default dwell clicking, guarded pointer gestures,
  mouse takeover/return, careful/balanced/fast pacing, background preference,
  voice/pointer control commands, and verified undo (non-submit typed text,
  scrolls, checkboxes and supported window changes only; stack capped at 16,
  in memory). File copy/move is explicit source/destination through Finder,
  always confirmed, single regular file, no synthetic drag, no overwrite and
  no rollback claim. Pointer gestures and file drops re-verify policy at the
  execution boundary; read-only/profile rules apply to model steps, undo,
  Control Center actions, file drops and workflow replay. Unsupported undo
  cases (arbitrary clicks, submits, drags, native zoom, file drops) refuse
  instead of guessing.
- **Windows/Linux:** The agent can observe the target window’s accessibility
  tree and perform verified click/type/press/scroll through native adapters.
  Linux uses AT-SPI plus X11 XTest or the Wayland RemoteDesktop portal;
  Windows uses UI Automation plus Win32 SendInput helpers after verifying the
  target window is foreground. There is no
  Control Center overlay, numbering, grid, dwell click, pointer takeover,
  undo/steering or file copy/move UI. Password fields and blocked apps are
  refused and never read.
- **Known platform limits:**
  - **macOS:** Apps exposing no useful Accessibility tree (games, custom
    canvases) need opt-in Screenshot/Live/Adaptive capture and a vision-capable
    model; otherwise Windwake asks or stops rather than guessing coordinates.
  - **Linux X11:** Keys/scroll/pointer use XTest; activation uses EWMH.
  - **Linux Wayland:** Keyboard chords and PageUp/PageDown go through the XDG
    RemoteDesktop portal (system approval once per run; denial is reported).
    Native Wayland pointer control is not faked; controls without an AT-SPI
    action (some GTK4 checkboxes/switches) are reported as not clickable. The
    GlobalShortcuts portal binds `Ctrl+Alt+Space` only from Settings → General;
    otherwise the shortcut works only while a Windwake window is focused. GNOME
    needs toolkit accessibility enabled (Settings → Accessibility → Screen
    Reader or `gsettings set org.gnome.desktop.interface toolkit-accessibility true`).
  - **Windows:** A non-elevated Windwake cannot read or send input to elevated
    windows (UIPI); it reports the failure. UWP/packaged app trees vary by app.
    Global hotkey uses `RegisterHotKey` with an in-app fallback.

### Teaching (Watch & Learn), workflows and triggers

- **macOS:** Watch & Learn records semantic Accessibility actions in one
  explicitly consented app (no keylogging, no raw keyboard/mouse events, no
  secure fields or sensitive labels). Typed text becomes an empty required
  parameter rather than being stored; recordings stop at 30 actions or 20
  minutes and must be reviewed before saving. Workflows are local, validated,
  capped (30 actions, 20 parameters, 10 aliases, 10 triggers), and every replay
  step still goes through policy and approval. External shares are reviewed
  manually; they are not cryptographically signed.
- **Triggers (macOS only):** Off until **Triggers** is enabled in the
  Automations UI. Time checks run on a 30-second tick; clipboard triggers
  observe only `NSPasteboard.general.changeCount` (contents are never read) and
  require explicit per-workflow opt-in; file/folder triggers use vnode events
  for paths that exist when enabled; app-launch triggers use workspace launch
  notifications. Calendar triggers require an explicit calendar opt-in and
  only read events while triggers are on and a workflow needs them (EventKit
  observer + 15-second poll). Unattended runs never auto-approve: they defer at
  the first approval requirement and also stop/defer safely when the
  Automations window is not interactive. In-app notifications always work;
  system notifications are off by default and require an opt-in permission.
- **Teaching/trigger limits:** Recording does not capture scrolls, keyboard
  shortcuts, menus, drags or app-switch steps as a recorded flow. The recorder
  resolves clicks from a left-mouse-up monitor and field text when focus/click
  leaves the field or Stop is pressed; it does not cover secrets or apps that
  expose no AX controls. Calendar transition state, queued runs, undo and last
  fired state are in memory only; there is no background daemon while
  Windwake is quit and no persisted resume-past-approval checkpoint. Trigger
  freshness depends on reloading the library after external edits. Workflow
  replay does not prompt on a schedule if Windwake is closed.
- **Windows/Linux:** No Watch & Learn, saved workflows, aliases/quicklinks or
  triggers. Only local commands, the agent loop, approvals, pause/resume/stop,
  task progress and in-memory history exist.

### Local and cloud providers

- **Providers are explicit on every platform.** Windwake never switches
  provider or model automatically on failure or when a saved model disappears,
  and a running task keeps the model it started with.
- **macOS:** Supports OpenCode Go, OpenCode Console, optional Sign in with
  ChatGPT (browser OAuth PKCE S256 loopback; Keychain token storage), OpenAI
  API, Anthropic, Gemini, OpenRouter, Groq, Mistral, DeepSeek, custom HTTPS
  endpoint, and local loopback providers (Ollama, LM Studio, llama.cpp, MLX,
  local OpenAI-compatible). Catalogs are fetched on request, searchable,
  cached with stale indicators and allow manual exact model IDs. Keys live in
  Keychain only when saved; plans/accounts are separate. Egress modes are
  explicit: local-only blocks cloud inference, cloud catalogs/connection tests
  and visual sends; hybrid cloud requires permission. Budgets and
  authorized-only fallback are implemented; usage is recorded per completed
  reply. GGUF download is explicit user action with host allowlist and
  optional SHA-256/size verification (no server spawning).
- **Provider limits (macOS):** Budget ledgers reset on app restart; there is
  no mid-request cancellation for a budget overshoot; a reply already in flight
  may finish. Visual usage is counted as total tokens (no prompt/completion
  split). Unknown model pricing fails closed for cost budgets unless allowed.
  There is no automatic fallback after dispatch, and no cloud/provider
  fallback in local-only mode. Custom endpoints and local servers must follow
  the endpoint policy (HTTPS for cloud with no credentials in URL; loopback
  only for local). In local-only mode a cloud selection fails closed at the
  routing/egress gate instead of silently switching models or sending.
- **Windows/Linux:** Supports explicit **Local model** (OpenAI-compatible
  loopback only, default `http://127.0.0.1:11434/v1`), **OpenCode Go**,
  **OpenCode Console**, and **OpenAI-compatible cloud** (HTTPS + API key).
  Catalogs refresh only on request, are searchable/cached with stale
  indicators, and accept manual exact model IDs. Connection test and model
  catalogs are separate from task runs. Keys are stored in Secret Service
  (Linux) or Credential Manager (Windows) only when **Save key** is pressed;
  otherwise they stay in memory for the session and never enter preferences
  files. Redirects are not followed and endpoints are validated.
- **Provider limits (Windows/Linux):** No Sign in with ChatGPT OAuth/Responses
  transport (use an OpenAI-compatible API-key endpoint), no Anthropic/Gemini/
  OpenRouter/etc. native providers, no routing/egress modes/budgets/fallback,
  no local GGUF manager, no vision/image payloads. Replies are non-streaming
  single JSON completions and proxy environment variables are not applied.
  Local servers remain user-managed external processes.

### Voice

- **macOS:** Local transcription runs through the pinned transcription-only
  Afterquill bundle (`Contents/Resources/speech/`); no model weights are
  bundled and models are downloaded or imported only on explicit user action.
  Audio stays on the Mac; raw audio is never sent to the reasoning provider.
  Voice features include the optional wake phrase (off by default), custom
  aliases, push-to-talk/hands-free input modes, partial text shown for display
  only (never executed), final-only commands, editable previews, contextual
  dictation guarded against secure fields, personal dictionary/snippets,
  language and Hinglish normalization, local spoken responses/read selection,
  microphone picker, noise/quiet-speech handling, and battery/performance
  controls. Spoken “yes”/approval is always blocked. Duplex suppression mutes
  the mic while speaking, so wake-word barge-in during spoken output is not
  enabled; use the interrupt button/shortcut or start push-to-talk.
- **Voice limits (macOS):** Real microphone/TTS/CoreAudio device switching
  and the private Afterquill helper IPC still require validation on real
  Apple silicon hardware; offline tests exercise the contract with fixtures.
  Partial/Hinglish thresholds are heuristics, not full voice-activity
  detection. Wake listening is a deliberate Settings opt-in; it is not a
  hidden always-on recorder.
- **Windows/Linux:** Explicit click-to-listen only (no always-on wake phrase,
  no background listening, no speech synthesis/spoken answers, no contextual
  dictation, no custom aliases). Audio is captured only while listening to a
  private temporary 16 kHz mono WAV and deleted after local `whisper-cli`
  transcription; final transcripts become an editable preview and run after a
  short grace period unless typing cancels them. Spoken approvals are refused;
  “stop”/“never mind” work. `whisper-cli` and a ggml model are external and
  never bundled or downloaded; configure paths in Settings → Voice. POSIX
  fixture tests cover the CLI contract; Windows uses WinMM capture and needs
  real hardware verification. Typing always works without speech.

### Memory

- **macOS:** Local personal memory is **off by default** and opt-in. Entries
  are user-edited/imported aliases, preferences, corrections, folders and task
  context with expiry (default 90 days, configurable), stored in a private
  local file under `~/Library/Application Support/app.openfall.desktop/memory.json`.
  Secrets (passwords/tokens/keys) are rejected; nothing is learned
  automatically; private mode disables reading and writing; entries can be
  pruned, exported or wiped. Memory context enters prompts only when enabled
  and outside private mode.
- **Memory limits (macOS):** Local file only — no sync, no cloud memory, no
  automatic extraction from tasks, and expanded context is still sent to the
  configured AI provider for that task (see Privacy).
- **Windows/Linux:** No persistent personal memory. Only in-memory session
  history (cleared on quit) and non-secret preferences/catalog cache are
  stored locally.

### Privacy

- **Common rules:** Desktop observation/control and local speech happen on
  this computer; longer AI tasks send text context to the chosen provider.
  Browser history is read in place, read-only, and never copied; matched
  titles/addresses sent to a provider omit query strings and fragments and are
  limited (up to five) when applicable. Password fields are never read;
  blocked apps (terminals, password managers, system settings, Windwake
  itself, etc.) are excluded. Errors are redacted for credential-like values.
  No telemetry, no Windwake account, no background collection.
- **macOS specifics:** Observation defaults to **Accessibility-only** with zero
  Screen Recording prompt and zero image payloads. Opt-in **Screenshot**,
  **Live** and **Adaptive** modes use ScreenCaptureKit with target selection,
  mandatory exclusions (including Windwake, blocked apps and private browsing),
  bounded local change detection, **no audio**, immediate teardown on
  Stop/Esc/end/error, explicit remote visual consent and a verified
  vision-capable model; frames are redacted before encoding (configured regions
  and whole-frame fallback; automatic redaction of dynamic AX rectangles is not
  wired). Optional local MP4 replay is off by default, **no audio**, stored
  privately (`0700`/`0600`) and never uploaded. Privacy Center provides
  profiles, read-only/private modes, outgoing preview, search/URL preview,
  network metadata (host/method/purpose/bytes only), capture privacy,
  redaction controls, retention/wipe and emergency stop. Local-only/hybrid
  egress gates block disallowed model/visual sends; the loop rechecks before
  sends and at action boundaries. Visual consent copy may still say “remote
  visual upload” for local providers.
- **Windows/Linux specifics:** Observation is Accessibility-tree only. There is
  no screenshot/screen-recording capture, image payload, live/adaptive visual
  mode or replay recording. Local commands, observation, control and speech
  transcription stay local; AI tasks send request/history plus readable text
  and control names/values (never password fields) of allowed apps/pages,
  including off-screen page text in the accessibility tree, to the configured
  provider over HTTPS (or loopback for Local). Preferences are atomic and
  private (`0600`/`0700` on POSIX; user ACLs on Windows) with no key fields;
  saved keys go only to the OS keyring. No background watcher/polling or
  always-on microphone exists.
- **Privacy limits (all platforms):** Page/app text is untrusted and can
  contain prompt injection; code policy is a guard, not a sandbox. Desktop
  Windows cannot read elevated windows; Linux Wayland portals require user
  approval and cannot be bypassed. `check-privacy.sh` (macOS/Swift files) and
  desktop static privacy tests guard specific invariants, not every possible
  data flow.

### Performance

- **macOS:** Observation reacts to Accessibility change notifications with
  bounded retries; live capture uses bounded change detection, adaptive
  sampling and caps, with low-power/battery/thermal throttling and pause
  thresholds; replay is capped by duration/storage and pauses/suspends as
  configured. Speech exposes partial-transcript, warm-helper and battery-saver
  controls with latency tracking; Reduce Motion is honored. Background
  triggers tick at 30 s (calendar 15 s) only while explicitly enabled and
  Windwake is running.
- **Windows/Linux:** No capture/screenshot pipeline and no background polling;
  UI animations honor the Reduce Motion setting and stop timers when not
  visible; speech recording is capped at 30 seconds and the preview grace
  timer is one-shot. The PySide6 build is larger than the macOS native app and
  has not been benchmarked for memory/CPU across real hardware sessions.
- **All platforms:** No percentile/list rendering benchmark is claimed on
  Windows/Linux; interactive performance on real desktops remains a manual
  check. Offscreen Qt/CI tests verify behavior, not rendering speed.

### Accessibility

- **macOS:** Uses the Accessibility API to read controls/text and perform
  verified actions, plus VoiceOver announcements/values/labels, keyboard
  reachable controls, a high-contrast overlay and system Increase Contrast
  support. The app itself is a normal macOS app and can be driven by
  VoiceOver; Control Center uses real focusable buttons and labels.
- **Windows/Linux:** Reads native Accessibility trees (Windows UI Automation,
  Linux AT-SPI) and exposes Qt accessible names/descriptions on the prompt,
  microphone and settings surfaces; keyboard shortcuts cover the bar, settings,
  close and stop. The visual system offers Dark/Light/System themes and Reduce
  Motion.
- **Accessibility limits:** Apps that expose little/no accessibility tree
  cannot be controlled via accessibility APIs; on macOS opt-in private visual
  capture with a vision-capable model is the fallback path, while desktop
  reports insufficient context or refuses rather than guessing. Linux needs
  AT-SPI/toolkit accessibility; Wayland has the portal/pointer limits above.
  Desktop has no high-contrast overlay/theme equivalent verified against OS
  high-contrast settings, and no screen-reader audit on real Windows/Linux
  hardware has been run yet.

## Testing map

All tests are offline unless explicitly noted; provider keys are removed from
the environment in CI so tests never make live model calls. `scripts/check-*`
run on Linux and macOS hosts from the repository root.

| Area | Command(s) |
| --- | --- |
| Privacy/capture/voice static and packaging checks | `bash scripts/check-privacy.sh`, `bash scripts/check-capture-offline.sh`, `bash scripts/check-voice-offline.sh`, `bash scripts/check-voice-roadmap-offline.sh`, `bash scripts/check-packaging-offline.sh` |
| Read-only/profile gates (static + Swift harness when Swift exists) | `python3 scripts/check-readonly-offline.py` |
| Controls/accessibility roadmap static + pure mirrors | `python3 scripts/check-control-offline.py .` |
| Teaching/workflows/triggers static | `python3 scripts/check-workflows-offline.py .` |
| Desktop engine/UI/adapters/tests (Linux) | `bash desktop/scripts/test.sh -rs` (or under `dbus-run-session -- xvfb-run -a -s "-screen 0 1280x900x24" bash desktop/scripts/test.sh -rs` for real AT-SPI/X11 fixtures; `WINDWAKE_TEST_REAL_AUDIO=1` opts into real sound capture) |
| Desktop engine/UI/adapters/tests (Windows, from Windows PowerShell) | `$env:QT_QPA_PLATFORM="offscreen"; $env:WINDWAKE_DISABLE_HOTKEY="1"; $env:WINDWAKE_TESTING="1"; python -m pytest desktop/tests -q -rs` |
| Real UI Automation (Windows, opt-in interactive desktop) | Set `$env:WINDWAKE_TEST_REAL_WINDOWS="1"` before the Windows test command |
| Linux package smoke test | `bash desktop/scripts/package-linux.sh && bash desktop/scripts/verify-linux-package.sh` |
| Windows package smoke test | `powershell -ExecutionPolicy Bypass -File desktop\scripts\package-windows.ps1` then `python scripts/check-ci-checksums.py desktop/dist/windows` |
| Swift suite (macOS only, macOS 26 SDK) | `swift run OpenfallChecks`, `bash scripts/check-voice-session.sh`, `bash scripts/check-readiness.sh` (real UI smoke checks; see Development notes) |
| CI workflow contract and artifact selftest | `python3 scripts/ci-check-workflows.py`, `python3 scripts/ci-test-artifacts.py selftest` |

The three-platform CI contract lives in `.github/workflows/ci.yml` and is
documented in [next-ci.md](next-ci.md). A download is delivered only when the
macOS, Windows and Linux jobs all pass; otherwise failure logs are uploaded
and no final test artifact is produced. See the root README's Testing section
for the short local command list.
