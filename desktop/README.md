# Windwake desktop — Windows 11 & Linux

Windwake is a desktop assistant that works in the apps you already use. Press
**Ctrl+Alt+Space**, type or say a request, and stay in control: Windwake opens
apps and sites, reads the current window through the operating system's
accessibility tree, acts one verified step at a time, and asks before anything
serious. The existing macOS SwiftUI app is separate and unchanged; this tree
holds the **Windows 11** and **Linux** desktop app.

Build, test and packaging commands live in [BUILD.md](BUILD.md). The
cross-platform feature/limits matrix (including which macOS features are
intentionally absent here) is in
[../docs/platform-support.md](../docs/platform-support.md).

## What works

- **Airflow UI** matching the macOS design language: arctic-midnight Dark
  (default), Light and System themes; Highwind Ice icon; 56-strand reactive
  Airflow ribbon; serif prompt typography; pill buttons; status pills that show
  state and honest source (local, microphone, remote AI, waiting); a floating
  compact bar and a compact task card.
- **Typed or spoken requests.** Local speech transcribes on this computer.
- **Local commands without any AI provider:** open an installed app, fixed
  Google web search, exact percentage arithmetic, and “Open my …” matches from
  your own browser history.
- **Local and cloud model selection.** Choose explicitly between:
  - **Local model** — an OpenAI-compatible server on loopback only, such as
    Ollama (`http://127.0.0.1:11434/v1`) or llama.cpp. Prompts stay on this
    computer.
  - **OpenCode Go** — cloud plan endpoint, key required.
  - **OpenCode Console** — pay-as-you-go cloud endpoint, key required.
  - **OpenAI-compatible cloud** — any HTTPS OpenAI-compatible endpoint with an
    API key (for example OpenAI or a team gateway).
  Model catalogs are fetched only when you press Refresh, searchable, cached
  with a stale indicator, and a manual exact model ID is always allowed.
  Windwake **never** switches provider or model automatically on a failure or
  when a saved model disappears. A running task keeps the model it started with.
- **Step-by-step agent loop (max 30 steps):** observe → model proposes one JSON
  step (or up to five click/type/press steps for the same screen) → policy in
  code checks it → act → observe again. Loops are cut off after the same step
  has no effect twice; four failures or declines stop the task. There is **no
  shell, script or arbitrary command step** a model can emit.
- **Approvals and questions:** visible approval card with action, target,
  payload and reason; Allow / Don’t allow; typed answers to agent questions.
  Plausible policy defaults: *Ask before something serious* is **on**, *Ask
  before each new app or site* is off (same as macOS). Hard refusals are always
  on: password fields, password managers, terminals, system settings, registry
  editors, unsafe URLs, non-https public addresses, credential-bearing URLs.
- **Pause, resume, stop:** Pause holds before the next decision, observation or
  action (including after an in-flight model reply); Stop, `Esc` and the spoken
  word “stop” always end a task, even while paused. The bar stays usable while a
  task runs and pops up automatically when a task needs approval or an answer.
- **Task progress:** goal, step count (out of 30), honest phase (Preparing,
  Working, Needs approval, Needs input, Completed, Cancelled, Failed), live step
  log with outcomes, observation status (for example “Reading Firefox page text
  and controls”), token count from reported usage only, and finished/stopped
  reasons. No invented completion percentages.
- **Session history** kept in memory only (cleared on quit), with Run again and
  Clear. Saved workflows from macOS are not read or written.
- **Capability checks:** Permissions page reports real status, backend and
  remediation for AT-SPI/UIA control, input injection, observation scope,
  global hotkey, speech, microphone, key storage and browser history. “Check
  again” re-probes; nothing is pretended.
- **Setup:** API keys are stored only when you press **Save key**, in the Linux
  Secret Service (libsecret) or Windows Credential Manager. Without a usable
  keyring keys stay in memory for the session and are never written to
  preferences. Preference files are written atomically (`0600` / `0700` on
  POSIX); provider keys never appear in them.
- **Speech:** only while you explicitly listen, audio is captured to a private
  temporary WAV (16 kHz mono), transcribed by a local `whisper-cli` executable +
  ggml model, and the WAV is deleted immediately. Final transcripts become an
  editable preview and run after a short grace period; typing cancels it.
  Spoken “yes”/“approve” is blocked and is never consent. There is **no
  always-on wake phrase** on desktop, and no background listening.

## Platform adapters (real paths)

### Linux

- **Observation/control:** AT-SPI (PyGObject `Atspi`) walks the front window’s
  accessibility tree (bounded by 9,000 nodes / 3 s / 400 controls), reads
  labels, text and control values, presses controls through AT-SPI actions, and
  edits text fields through `EditableText`. Password fields (`password text` /
  password state) never have values read and are never descended into;
  clicking or typing into them is refused.
- **Target verification:** before every click/type the control is re-checked
  (same process/app, role kind, not secure, enabled, same label, fresh
  observation). A changed, removed or renamed control is refused.
- **Keyboard & scroll:** X11 sessions use XTest (`libX11`/`libXtst` via ctypes)
  for keys, pointer fallback and wheel scroll, and EWMH activation. Wayland
  sessions use the **XDG RemoteDesktop portal** for keyboard chords and
  PageUp/PageDown scrolling; the system asks for approval once per run and a
  denial is reported, never bypassed. Pointer input on native Wayland is not
  faked; controls without an AT-SPI action are reported as not clickable instead
  of guessing coordinates. Some GTK4 checkboxes/switches expose no action.
- **Global hotkey:** X11 uses `XGrabKey`; Wayland can bind Ctrl+Alt+Space
  through the **GlobalShortcuts portal** from Settings → General (explicit
  user action, system approval). Ctrl+Alt+Space always works while a Windwake
  window is focused.
- **Apps:** scans `.desktop` files from XDG application dirs (plus Flatpak/Snap
  exports), parses `Exec` as an argv list (no shell), filters hidden/disabled,
  terminal emulators and blocked apps. Launches via `Popen` with a sanitized
  environment.
- **Speech:** `parecord`, `pw-record` or `arecord` to a private temp WAV;
  `whisper-cli` locally. Both are optional external tools.
- **History:** reads Chromium-family and Firefox SQLite history in place with
  `mode=ro&immutable=1`; nothing is copied or written; query-bearing URLs are
  skipped at the SQL layer and stripped from matches.
- **Keys:** Secret Service via libsecret.

### Windows 11

- **Observation/control:** Microsoft **UI Automation** through the pure-Python
  `uiautomation` package (`comtypes`). Every UIA call runs on one dedicated STA
  thread so COM objects never cross apartments. The adapter reads the target
  top-level window’s UIA tree (labels, text, edit/document values, buttons,
  links, check boxes, radio buttons, menus, tabs), presses controls through UIA
  patterns (`Invoke`, `Toggle`, `SelectionItem`, `ExpandCollapse`,
  `LegacyIAccessible`) or a verified pointer click, edits fields through
  `ValuePattern` with a keyboard fallback, and re-verifies the target before
  acting. Password controls (`IsPassword`) are never read and are refused.
- **Keyboard/scroll:** Win32 `SendInput` helpers via `uiautomation` after
  verifying the target window is foreground; scrolling moves the pointer to a
  point owned by the target window (avoids overlays) and sends wheel events.
- **Apps:** built-ins (Notepad, Calculator, Paint, File Explorer) plus Start
  Menu `.lnk` shortcuts resolved to `.exe` targets; terminal, PowerShell,
  Settings, Registry Editor, credential/password managers and uninstallers are
  filtered out and blocked again at launch and policy time. Launches use
  `ShellExecuteW` (no shell).
- **Global hotkey:** `RegisterHotKey` (Ctrl+Alt+Space) with a Qt native event
  filter; falls back to the in-app shortcut if the combination is taken.
- **Speech:** WinMM `waveIn` 16 kHz mono capture to a private temp WAV;
  `whisper-cli.exe` locally.
- **History:** Chromium-family and Firefox profile SQLite files read with
  `mode=ro&immutable=1`.
- **Keys:** Windows Credential Manager (`advapi32` `CredWriteW`/`CredReadW`).

## Privacy

**Not all processing is local.** Local commands, accessibility observation,
desktop control and speech transcription happen on this computer. Longer tasks
send text to your chosen AI provider:

- **Sent for AI tasks:** your request, step history/notes, and the readable
  text and control names/values (never password fields) of apps and pages the
  task is allowed to use. For a browser page this includes off-screen page text
  inside the accessibility tree. Browser-history matches add up to five page
  titles and addresses **without query strings or fragments**, read-only in
  place. Cloud providers receive this over HTTPS with your key.
- **Never sent:** raw audio (transcribed locally, temporary WAV deleted),
  password field values, contents of apps not granted to the task, contents of
  blocked apps (terminals, password managers, system settings, Windwake
  itself), preferences keys, or anything from background collection (there is
  none).
- **Not implemented on desktop:** screenshot/screen-recording capture, image
  payloads, live/adaptive visual modes, and MP4 replay recording. Observation
  is Accessibility-tree only. No background watcher, polling of windows, or
  always-on microphone exists.
- Scrub credentials from errors/diagnostics (`SecretRedactor` equivalent);
  provider redirects are not followed; endpoints are validated (loopback for
  Local, HTTPS for cloud, fixed trusted origins for OpenCode).
- Untrusted screen content is fenced in `SCREEN … (end of SCREEN)` and marked
  untrusted in the prompt, but **policy enforcement in code is a guard against
  mistakes, not a sandbox.** Watch what the agent does and keep serious-approval
  on.

## Keyboard and voice

| Do this | Result |
| --- | --- |
| `Ctrl+Alt+Space` | Open or close the compact bar (global where available; explicit Wayland portal bind in Settings → General) |
| `Return` | Run the typed request / submit an answer |
| `Esc` | Stop the running task, cancel listening, clear the draft, or close the bar |
| `Ctrl+,` | Open Settings |
| `Ctrl+W` | Close/hide the Home window |
| `Ctrl+R` (Home) | Re-check capabilities |
| Say “stop” / “never mind” | Stop the running task or drop the voice preview (voice approvals are always refused) |
| Click the microphone | Start/stop local listening; a finished transcript is shown, then runs after a short pause unless you type or press Esc |

The bar lives over other apps, stays until closed, and the Home window keeps
session history. On systems without a usable tray, closing Home quits Windwake;
with a tray, Home hides to the tray and Quit is in its menu.

## Honest limits (read before relying on it)

- **Platforms:** Windows 11 x64 and Linux (X11 or Wayland) only. macOS keeps its
  SwiftUI app. Apple silicon/macOS-specific capture and speech-helper features
  are not ported.
- **Accessibility-only observation:** apps that expose little or no
  accessibility tree (games, custom canvases, some Electron/native Wayland apps
  with toolkit accessibility off) cannot be read or driven reliably. Windwake
  reports insufficient context and asks for guidance or stops instead of
  guessing coordinates. On GNOME, enable Settings → Accessibility → Screen
  Reader (or `gsettings set org.gnome.desktop.interface toolkit-accessibility
  true`) so normal apps expose controls; the Permissions page shows this.
- **Linux Wayland input:** keyboard/scroll goes through the RemoteDesktop
  portal (user approval once per run). Pointer control and controls without an
  AT-SPI action (for example some GTK4 check boxes) are not available on native
  Wayland; direct field editing and AT-SPI actions are. On Wayland, always-on
  top positioning is controlled by the compositor.
- **Windows UIPI:** a non-elevated Windwake cannot read or send input to elevated
  windows; it reports failures instead of trying to bypass them. UWP/packaged
  app trees vary by app.
- **Speech is external:** no model or whisper.cpp binary is bundled or
  downloaded. Install `whisper-cli` (+ a ggml model) and configure paths in
  Settings → Voice. Always-on wake phrase and speech synthesis are not
  implemented; typing always works without speech. Only POSIX fixture tests
  exercise the CLI path in this repo; Windows speech uses the same argv
  contract plus WinMM capture and should be verified on real hardware.
- **Providers:** OpenCode Go, OpenCode Console and OpenAI-compatible endpoints
  (chat completions) are supported. macOS’s optional **Sign in with ChatGPT**
  OAuth flow and Responses API transport are **not** ported; use an
  OpenAI-compatible API key endpoint instead. Streaming is not used (each reply
  is one JSON completion). Proxy environment variables are not applied.
- **History/sites:** local matching needs visit counts/clear titles like the
  macOS app; it opens the default browser (no per-browser profile selection).
- **Desktop-only omissions vs macOS:** screenshot/live/adaptive modes, visual
  consent, local MP4 replay, saved workflows and the step-by-step panel, wake
  word, undo/steering. Pause/resume/stop, approvals, progress, history, local
  speech, keyring, and provider/model selection are implemented.
- **Packaging:** Windows installer signing/notarization is not configured;
  Linux packages rely on system `python3-gi` and desktop portal/keyring
  packages. See BUILD.md for artifact and verification details.

## Architecture

```
desktop/
  windwake_desktop/
    core/        shared portable engine (no Qt, no OS calls)
      types.py         ScreenState/Control/Step, prompt rendering caps, URL validation
      policy.py        AgentPolicy + Approvals (hard limits, serious/everyday decisions)
      intake.py        final-only speech intake, voice-approval refusal, CommandLanguage, WebSearch
      local_commands.py  open/search/click/scroll parsing, exact Percentage arithmetic
      sites.py         SiteBook matching + read-only history SQLite reading
      providers.py     endpoint policy, HTTP client, catalogs, selection, connection test
      engine.py        AgentPrompt strict JSON + 30-step loop with pause/resume/stop
      speech.py        local whisper.cpp invoke, temp WAV lifecycle, env scrubbing
      storage.py       atomic preferences, catalog cache, memory key store
      privacy.py       secret redaction + SecretValue
      task_phase.py    phase labels/sources + ApprovalDetails parsing
    platform/    native adapters + capability probes
      linux.py         AT-SPI observation/actions + Linux orchestration + capabilities
      linux_portals.py XDG RemoteDesktop / GlobalShortcuts portal client
      linux_x11.py     X11 XTest input + window activation/origin
      apps_linux.py    .desktop catalog + history locations
      windows.py       Windows UI Automation adapter on a dedicated STA thread
      audio.py         Linux pw-record/parecord/arecord, Windows WinMM recorders
      secrets.py       libsecret / Windows Credential Manager
      base.py          Capability + DesktopAdapter protocol
    ui/          PySide6 Airflow UI
      theme.py icons.py widgets.py task_views.py
      home_window.py quick_bar.py settings_dialog.py
      controller.py hotkeys.py app.py
    cli.py       --version, --self-check, --list-apps
  tests/         offline unit, real Linux AT-SPI/X11/portal tests, Qt offscreen UI tests
  scripts/       test.sh, run-linux.sh, dev-venv.sh, package-linux.sh, package-windows.ps1
```

The macOS SwiftUI code under `Sources/`, `Tests/`, `Package.swift` and
`scripts/` in the repository root is untouched.
