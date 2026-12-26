# Windwake desktop (Windows 11 + Linux) — build, test and package

This directory is the cross-platform home of Windwake's **Windows 11** and **Linux** desktop
app. The existing macOS SwiftUI app (`Sources/`, `Package.swift`, `scripts/`) is untouched and
keeps its full build/release flow.

The desktop app is a Python 3 application with three layers:

| Layer | Path | What it is |
| --- | --- | --- |
| Shared portable engine | `windwake_desktop/core/` | No UI and no OS calls. Policy, command intake, local commands, site matching, provider HTTP clients, the 30-step agent loop, storage, redaction. |
| Native platform adapters | `windwake_desktop/platform/` | Windows UI Automation + Win32 input/keyring/audio; Linux AT-SPI + X11 XTest + Wayland XDG portals + Secret Service + PipeWire/ALSA capture. Capability probes live here. |
| Airflow UI | `windwake_desktop/ui/` | PySide6 (Qt 6) implementation of the Windwake Airflow dark/light design: home window, floating bar, agent card, approvals, settings, speech. |

`windwake_desktop/__main__.py` is the entry point (`python -m windwake_desktop`). It also has
offline diagnostics: `--self-check` prints capability JSON, `--list-apps` prints the resolved app
catalog, `--version` prints the version.

---

## 1. Prerequisites

### All platforms

- Python **3.11+** (tested here with CPython 3.14 on Ubuntu 24.04; Windows CI: Python 3.12+).
- Network access only for `pip install`. Running Windwake needs no Windwake account; cloud AI
  providers are optional and only contacted after you configure and run a task.

### Linux runtime dependencies (Ubuntu 24.04 / Debian names)

```sh
sudo apt-get install -y \
  python3 python3-venv python3-pip \
  python3-gi gir1.2-gtk-4.0 gir1.2-atspi-2.0 gir1.2-secret-1 at-spi2-core \
  libgtk-4-1 libatspi2.0-0 libsecret-1-0 \
  xdg-desktop-portal xdg-desktop-portal-gnome \
  libx11-6 libxtst6 xdg-utils \
  pipewire-bin alsa-utils \
  libxcb-cursor0 libegl1 libgl1 libfontconfig1 libdbus-1-3
```

What each group buys you:

- `python3-gi`, `gir1.2-atspi-2.0`, `at-spi2-core`: real desktop observation/control through
  **AT-SPI** (`windwake_desktop/platform/linux.py`). Without AT-SPI the app still starts, local
  commands work, and the Permissions page truthfully reports that control is unavailable.
- `gir1.2-secret-1`: saving provider keys in the desktop keyring (libsecret / Secret Service).
  If no keyring is available keys stay in memory for the session; they are never written to
  preferences files.
- `xdg-desktop-portal` + a backend: on Wayland, **RemoteDesktop** is used for key injection
  (Enter/Tab/shortcuts/PageUp/PageDown) and **GlobalShortcuts** can bind the global hotkey;
  both ask for system approval the first time and are optional. X11 sessions use XTest
  directly (`libxtst6`).
- `pipewire-bin` (`pw-record`) or `alsa-utils` (`arecord`): microphone capture for local
  speech transcription. Nothing is captured unless you explicitly start listening.
- `libgtk-4-1` and `gir1.2-gtk-4.0` are needed by the integration test target
  (`tests/fixtures/gtk_target.py`), not by the app itself (the app is Qt).
- `libxcb-cursor0` is required by Qt 6's xcb platform plugin.

Notes for sessions:

- GNOME exposes application accessibility trees only when toolkit accessibility is on. Turn on
  **Settings → Accessibility → Screen Reader**, or run:
  `gsettings set org.gnome.desktop.interface toolkit-accessibility true`.
  The app's Permissions page shows whether AT-SPI is reachable. Apps started with
  `GTK_A11Y=atspi` (GTK4) or native Qt/Electron apps with accessibility enabled expose controls
  regardless. Wayland input via portals also depends on the compositor's portal backend.
- Linux speech uses an external local **whisper.cpp** CLI (`whisper-cli` + a ggml model file).
  No model is bundled or downloaded automatically. Configure paths in **Settings → Voice**.
  Typing works without it.
- Legacy X11 sessions: if `XDG_SESSION_TYPE=x11` (or `WAYLAND_DISPLAY` is unset) and `DISPLAY`
  is set, XTest is used for pointer/keyboard fallback and `_NET_ACTIVE_WINDOW` for window
  activation.

### Windows 11 runtime dependencies

- Windows 11 (x64). No separate system packages are needed for desktop observation/control:
  **UI Automation** is built into Windows and driven through the pure-Python `uiautomation`
  package (which wraps `UIAutomationCore.dll` with `comtypes`).
- Windows Credential Manager (`advapi32`) stores saved provider keys.
- Microphone capture uses WinMM (`winmm.dll`) via `ctypes`; local transcription uses an external
  local `whisper-cli.exe` + ggml model (configure paths in **Settings → Voice**).
- Windows 11 Notepad/Calculator/Explorer and regular Win32/UWP/WPF/Chromium/Electron apps are
  reachable through UI Automation. Elevated apps cannot be driven from a non-elevated Windwake
  process (Windows UIPI); the app reports this rather than bypassing it.

---

## 2. Install Python dependencies

Run from the repository root (`/path/to/openfall`), or from `desktop/` with adjusted paths.

### Linux (development)

PyGObject/AT-SPI/Secret come from system packages (see apt list above), so the venv must see
system site-packages. The helper creates the venv, bootstraps pip if `python3-venv` is missing,
and installs the pinned dependencies:

```sh
desktop/scripts/dev-venv.sh .venv
. .venv/bin/activate
python3 -m pip install -r desktop/requirements-dev.txt   # only if you add dependencies later
```

Or manually:

```sh
python3 -m venv --system-site-packages .venv
. .venv/bin/activate
python3 -m pip install --upgrade pip
python3 -m pip install -r desktop/requirements-dev.txt
```

### Windows (development / CI)

```powershell
py -3.12 -m venv .venv
.\.venv\Scripts\python.exe -m pip install --upgrade pip
.\.venv\Scripts\python.exe -m pip install -r desktop\requirements-dev.txt -r desktop\requirements-windows.txt
```

`requirements.txt` pins `PySide6-Essentials==6.12.1` (Qt Core/Gui/Widgets/Network/Svg — the
smaller wheel; QtWebEngine is **not** used). `requirements-windows.txt` adds
`uiautomation==2.0.29` and `comtypes==1.5.1`. Linux additionally needs the `python3-gi`
system package for AT-SPI/Secret (not installable through pip).

---

## 3. Run

Linux:

```sh
. .venv/bin/activate
PYTHONPATH=desktop python3 -m windwake_desktop
# or:
desktop/scripts/run-linux.sh
```

Windows:

```powershell
$env:PYTHONPATH = "desktop"
.\.venv\Scripts\python.exe -m windwake_desktop
```

Offline diagnostics (no network, no UI needed for `--self-check`):

```sh
PYTHONPATH=desktop python3 -m windwake_desktop --self-check
PYTHONPATH=desktop python3 -m windwake_desktop --list-apps
PYTHONPATH=desktop python3 -m windwake_desktop --version
```

---

## 4. Test

```sh
# Linux: core unit tests + real Linux adapter integration tests + Qt offscreen UI tests
bash desktop/scripts/test.sh

# Windows (PowerShell): core + Windows adapter tests (Linux/macOS-only tests skip)
$env:QT_QPA_PLATFORM = "offscreen"
$env:WINDWAKE_DISABLE_HOTKEY = "1"
$env:WINDWAKE_TESTING = "1"
python -m pytest desktop/tests -q -rs
```

`desktop/scripts/test.sh` runs `$PYTHON -m pytest desktop/tests -q` (default `python3`) with:

- provider API keys removed from the environment (no accidental live calls),
- `QT_QPA_PLATFORM=offscreen` for UI tests so they never steal focus or open real windows,
- `WINDWAKE_DISABLE_HOTKEY=1` so tests never grab a real global shortcut,
- real Linux adapter tests that launch the local GTK4 target fixture and exercise AT-SPI,
  X11 input and D-Bus portals when a session bus/display is available; they skip cleanly with
  a reason on a headless container without a session bus. Portal client tests additionally run
  against a private `dbus-daemon` mock portal unconditionally.

On a headless Linux host run the suite under a session bus and virtual display so the real
AT-SPI/X11 tests can run: `dbus-run-session -- xvfb-run -a -s "-screen 0 1280x900x24" bash desktop/scripts/test.sh -rs`.
Do not override `AT_SPI_BUS_ADDRESS`; GTK/libatspi discover the accessibility bus through the
session bus and X display. `desktop/scripts/test.sh` is the canonical Linux command and CI calls
it directly; Windows CI runs the PowerShell command above with the same environment settings.

Local run on this Ubuntu 24.04 / GNOME Wayland session: `98 passed, 4 skipped` (skips: the
opt-in real sound-server capture `WINDWAKE_TEST_REAL_AUDIO=1` and three Windows-only tests).
The real audio capture test passed locally when enabled. Windows UIA tests run only on Windows.

Test suites:

| File | Covers |
| --- | --- |
| `tests/test_policy.py` | Hard limits: blocked apps, password fields, risky/serious approvals, URL rules, private hosts, goal-word matching. |
| `tests/test_intake.py` | Final-only speech intake, duplicate/late event dropping, stop phrases, spoken-approval refusal, control/bidi rejection, command normalization, web-search validation. |
| `tests/test_local_commands.py` | Offline local commands: open installed app, web search, percentage math, safe-name validation. |
| `tests/test_sites.py` | Read-only SiteBook matching + history cleaning and query stripping. |
| `tests/test_engine.py` | Agent loop: observe/decide/act, approvals, ask/answer, batch steps, invalidation, duplicate loop guard, max steps, failures, stop, pause/resume, prompt rendering caps & password redaction, hidden ungranted apps, no shell step exists. |
| `tests/test_providers.py` | Real HTTP against a loopback OpenAI-compatible mock: model catalog, chat completion, error classification, no automatic fallback, local URL restriction, secret redaction, connection test. |
| `tests/test_speech.py` | Temp WAV lifecycle, local `whisper-cli` invocation via a fixture executable, no audio upload, missing engine/model status, command intake wiring. |
| `tests/test_storage.py` | Atomic preferences, permissions, no secrets in files, catalog cache, keyring backend selection (real Secret Service round trip when available, always cleaned up). |
| `tests/test_linux_atspi.py` | **Real offline** GTK4 target via AT-SPI: tree read (text/entry/password/button/check), password value not read, button action changes state, direct text entry, target verification/refusal after change, blocked app filter, capability report. X11 XTest input path when an X11 display is reachable. |
| `tests/test_linux_portal.py` | Real D-Bus introspection of the installed portal when present + a private session-bus **mock portal service** that exercises the full RemoteDesktop handshake, keyboard injection calls, GlobalShortcuts bind, and denial handling. |
| `tests/test_ui.py` | Qt offscreen: Home, compact bar and Settings build; Airflow dark/light palette; local commands and history; approvals (Allow / Don’t allow), questions, pause/resume/stop; voice preview auto-run/cancel, blocked spoken approval, spoken stop; provider switch/endpoint validation, mock catalog refresh, model pick, connection test, key save/remove without secrets in prefs; permission switches and capability rows; ribbon/progress reduced-motion timers. Widgets are rendered offscreen in-memory; no screenshots are committed. |
| `tests/test_windows_uia.py` | Imports/guards on non-Windows; on Windows CI: capability report, blocked-app filtering in the Start Menu catalog, friendly names/chord coverage, and (with `WINDWAKE_TEST_REAL_WINDOWS=1` on an interactive desktop) a real UI Automation roundtrip opening Calculator and Notepad. |
| `tests/test_privacy_static.py` | Static audit: no `shell=True`, no `os.system`/`eval`/`exec` on model strings, no pickle/marshal, fixed-argv subprocesses, no network includes in adapters/speech, only fixed provider HTTP client and portal D-Bus, no background polling/watchers/timers beyond speech elapsed + one-shot voice grace, no secret fields in prefs, honest limits documented in README/BUILD. |

`tests/test_linux_portal.py` includes a private mock portal service (`tests/mock_portal.py`)
that speaks the real D-Bus interfaces on a private session bus, so RemoteDesktop handshake,
key injection calls, denial handling and GlobalShortcuts bind/activate are verified offline.

---

## 5. Package

### Linux

```sh
bash desktop/scripts/package-linux.sh
```

Outputs (under `desktop/dist/linux/`):

- `Windwake-linux-x86_64.tar.gz` — relocatable folder containing the app source, a vendored
  `PySide6-Essentials` wheel install, generated Highwind icon PNGs, `Windwake.desktop`, and a
  `windwake` launcher. Requires system Python 3.11+ with `python3-gi` (AT-SPI/Secret) and the
  apt runtime list above; no pip install on the target machine.
- `windwake_<version>_amd64.deb` (when `dpkg-deb` is installed) — installs to
  `/opt/windwake`, `/usr/bin/windwake`, `/usr/share/applications/windwake.desktop`, icon into
  `/usr/share/icons/hicolor/...`; declares Depends on `python3`, `python3-gi`,
  `gir1.2-atspi-2.0`, `gir1.2-secret-1` and recommends `xdg-desktop-portal`, `pipewire-bin`.
- `SHA256SUMS.txt` — checksums of the above.

The script installs `requirements.txt` (PySide6-Essentials + shiboken6) into a reusable
`desktop/build/vendor-cache` the first time (network needed once, or set
`WINDWAKE_VENDOR_DIR=/path/to/preinstalled/target` to reuse an existing pip `--target` tree).
Generated icons come from `scripts/generate_icons.py` (offscreen Qt, no display needed).

Test the package without installing (also verifies archive layout, CLI diagnostics, checksums
and the `.deb` metadata/layout when present):

```sh
bash desktop/scripts/verify-linux-package.sh
```

On a headless host `--self-check` is run inside a private `dbus-run-session` because AT-SPI
introspection expects a session bus; without one, libatspi can abort instead of printing JSON.
The script still verifies `--version` and the archive when `dbus-run-session` is unavailable.

The package script removes previous `Windwake-linux-x86_64.tar.gz`, `windwake_*_amd64.deb`
and `SHA256SUMS.txt` before rebuilding so staging cannot pick up stale deliverables.

PyInstaller is intentionally not the default Linux packager because PyGObject (`gi`) must be
loaded from the system to match the desktop's typelibs; the launcher adds the system
`dist-packages` path for `gi` while keeping PySide6 pinned in `vendor/`.

### Windows 11 (run on Windows / Windows CI)

```powershell
powershell -ExecutionPolicy Bypass -File desktop\scripts\package-windows.ps1
```

Outputs (under `desktop\dist\windows\`):

- `Windwake\Windwake.exe` — PyInstaller **onedir** windowed executable (fast start, includes
  Python runtime, PySide6, `uiautomation`, `comtypes`); zip `Windwake-windows-x64.zip`.
- `Windwake-Setup-<version>.exe` — Inno Setup installer if `ISCC.exe` is on the runner
  (optional; install Inno Setup 6 on CI). Start-menu shortcut and uninstall entry.
- `SHA256SUMS.txt` — standard `<sha256>  <filename>` checksums for the zip and optional
  installer (verify with `python scripts/check-ci-checksums.py desktop/dist/windows`).

PyInstaller spec/hooks are generated by the script (`--windowed --name Windwake --collect-all
uiautomation --collect-all comtypes --add-data assets;assets`). The script extracts the zip
into the build directory to verify the `Windwake\Windwake.exe`, `README.md` and `LICENSE` layout
before writing checksums. No admin privileges are needed for normal use; the installer itself
can install per-user (`PrivilegesRequired=lowest`). The packaged executable is a GUI-subsystem
windowed binary; use a source checkout for console diagnostics (`python -m windwake_desktop
--self-check`).

---

## 6. CI and local reproduction

The three-platform CI workflow lives in `.github/workflows/ci.yml` (the earlier draft recipe
was merged into it; it is no longer a separate desktop-only recipe). It is non-publishing:
only `contents: read`, exact PR head checkout, no release/tag/push/PR-comment steps, and final
test artifacts are delivered only after all three platform jobs pass. Details of artifact
names, checksums, retention and retrieval are in [../docs/next-ci.md](../docs/next-ci.md).

- **Linux (`ubuntu-24.04`)**: runs the offline static checks (`privacy`, `packaging`, `capture`,
  `voice`, `read-only`, `control`, `workflows`), workflow/artifact selftests and shell/Python
  syntax checks; installs the runtime packages above (plus `xvfb`, `dbus-x11`, `xauth` and
  `at-spi2-core`, with `python3-gi` from apt); installs `desktop/requirements-dev.txt`; runs
  `desktop/scripts/test.sh -rs` inside `dbus-run-session -- xvfb-run -a -s "-screen 0 1280x900x24"`
  with `QT_QPA_PLATFORM=offscreen` and provider keys removed; builds the Linux archive/`.deb`
  with the CI test `VERSION`; runs `desktop/scripts/verify-linux-package.sh`; stages the
  archive and optional `.deb` with `scripts/ci-test-artifacts.py`.
- **Windows 11 compatible (`windows-2025`)**: installs `desktop/requirements-dev.txt` and
  `desktop/requirements-windows.txt`; runs `python -m pytest desktop/tests -q -rs` with
  `QT_QPA_PLATFORM=offscreen`, `WINDWAKE_DISABLE_HOTKEY=1` and provider keys removed; builds
  the PyInstaller package (plus Inno Setup installer only if `ISCC.exe` exists); verifies the
  packaged archive layout and checksums (`python scripts/ci-run-logged.py package-smoke --
  python scripts/check-ci-checksums.py desktop/dist/windows`); stages the zip and optional
  installer. `windows-2025` is GitHub's Windows Server 2025 x64 image for Windows 11 compatible
  builds, not a Windows 11 client; the real UI Automation roundtrip still needs
  `WINDWAKE_TEST_REAL_WINDOWS=1` on an interactive Windows 11 desktop.
- **macOS (`macos-26`, Apple silicon)**: runs offline checks including
  `scripts/check-readonly-offline.py` (which compiles the real `OpenfallCore` sources into a
  small offline harness when Swift is available), `swift run OpenfallChecks`,
  `scripts/check-voice-session.sh`, the pinned Afterquill speech bundle and DMG build/verification.

Linux and Windows CI run from a setup-python 3.12 interpreter; Linux imports system
`python3-gi` through `PYTHONPATH=desktop:/usr/lib/python3/dist-packages`. The private
mock-portal tests in `tests/test_linux_portal.py` always run; real AT-SPI/X11 fixture tests
run when the session bus and display expose the accessibility bridge and otherwise skip with
a reason visible in `-rs` output. CI leaves `AT_SPI_BUS_ADDRESS` unset so libatspi discovers
the session accessibility bus normally.

Local equivalents are the commands in section 4 plus:

```sh
python3 scripts/check-readonly-offline.py
python3 scripts/check-control-offline.py .
python3 scripts/check-workflows-offline.py .
python3 scripts/ci-check-workflows.py
python3 scripts/ci-test-artifacts.py selftest
bash desktop/scripts/verify-linux-package.sh
python3 scripts/check-ci-checksums.py desktop/dist/windows
```

`desktop/scripts/test.sh` is the canonical local Linux test command; CI calls it directly
under `dbus-run-session` + `xvfb-run`.

---

## 7. Manual verification checklist (before calling a build release-ready)

Run on a real session (GNOME Wayland, GNOME X11, Windows 11):

1. `python -m windwake_desktop --self-check` — confirm capability JSON matches the session:
   AT-SPI/UIA ready, input backend, keyring, speech, hotkey status. On a headless Linux host
   run it under `dbus-run-session` so AT-SPI has a session bus.
2. Home window: dark Airflow gradient, Highwind icon, ribbon, serif prompt, examples; switch
   appearance Dark → Light → System.
3. Local commands with no provider: `Open <installed app>`, `Search for ...`,
   `What is 15% of 8500?`, `Open my <site>` after enabling history matching.
4. Configure a local OpenAI-compatible endpoint (e.g. Ollama at `http://127.0.0.1:11434/v1`)
   and confirm a multi-step task requires no cloud key. Then configure a cloud provider key,
   save, inspect `~/.config/Windwake/prefs.json` (must contain no key), restart and verify the
   key is loaded from the keyring.
5. Start a task against a real app: watch progress/observation status, approve/decline a
   risky step (e.g. a Send button), answer a question, pause and resume, press Stop/Esc.
6. Speech: configure `whisper-cli` + model, record, confirm transcript fills the request, temp
   WAV deleted, no audio leaves the machine.
7. Linux Wayland: trigger a key-injection step and confirm the RemoteDesktop portal prompt
   appears once and is reused; deny it and confirm a clear error, not a crash.
8. Verify no network traffic except explicit provider catalog/connection/task requests and the
   browser you opened; no microphone or screen capture while idle.

See `desktop/README.md` for user-facing feature descriptions and the honest limits list.
