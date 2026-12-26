# Next CI: three-platform PR checks and test artifacts

This document describes the non-publishing GitHub Actions setup on `feat/windwake-next`:
pull-request checks build and test **macOS Apple Silicon**, **Windows 11 compatible** and
**Linux** builds, and deliver downloadable test artifacts with SHA-256 checksums for the
**exact PR head commit**. Nothing in the PR CI tags, publishes a release, merges, deploys or
updates the website.

## Workflows

| Workflow | Trigger | Purpose |
| --- | --- | --- |
| `.github/workflows/ci.yml` | `pull_request`, manual `workflow_dispatch` (test-only) | Offline checks, three-platform build/tests, gated test artifact delivery, failure logs |
| `.github/workflows/release.yml` | `push` tags `v*` (unchanged official flow), manual `workflow_dispatch` (artifact-only) | Tag-only official release, preserved and not run by this work |

PR artifact delivery does **not** depend on a manual workflow existing on `main` or on
`release.yml`: the artifacts are produced by `ci.yml` in the `pull_request` run for the PR
branch itself.

### Safety properties of `ci.yml`

- Triggers are only `pull_request` and test-only `workflow_dispatch`; there is no `push`,
  no tag trigger, no `pull_request_target`, no `workflow_run` and no deployment environment.
- Top-level `permissions: contents: read`; no job requests write permissions and no
  `secrets.*` or `github.token` values are referenced. Checkouts use
  `persist-credentials: false`.
- Platform jobs check out `needs.meta.outputs.checkout_ref`, which is
  `github.event.pull_request.head.sha` for PR runs (the exact head commit, **not** the
  synthetic merge commit returned by default `actions/checkout` on `pull_request`).
  Every job re-checks `git rev-parse HEAD` against that exact commit before using it.
- Final artifacts are uploaded only by the `deliver` job, which needs `meta`, `macos`,
  `windows` and `linux` and explicitly requires every result to be `success`
  (`always() && needs.<job>.result == 'success'` for all four). If any platform check or
  build fails, no final test artifact is delivered; failure logs are uploaded instead.
- No release, tag, publish, push, PR-merge or deployment commands exist in `ci.yml`.
- `release.yml` is left intact: official publishing remains conditional on a `v*` tag push;
  manual dispatch of `release.yml` never sets `publish=true`.

### `meta` job: exact commit, non-publishing version, artifact labels

- PR run: commit = `github.event.pull_request.head.sha`; version =
  `0.0.1-pr.<PR number>.<12-char commit>`; ref recorded as `refs/pull/<number>/head`.
- Manual `workflow_dispatch` test run: commit = `github.sha`; effective version =
  `<input version, default 0.0.1-dev>.<12-char commit>`. The input is validated for a
  digit start, `[0-9A-Za-z.+~-]`, no `..`, and max 80 characters.
- Final test artifact names include the platform (or `checksums` role), version and full
  40-character commit SHA; staging and failure-log artifacts include the platform and full
  commit SHA.

## What runs on each platform

The offline checks are the Swift/static checks (`privacy`, `packaging`, `capture`, `voice`,
`read-only`, plus `control` and `workflows` on Linux) and run without provider API keys
(`unset ...` before Swift and packaging runs); they make no model/API calls. macOS additionally
runs the native Swift test executable, voice session checks, Afterquill speech bundle build
and DMG packaging. The Linux job also runs the CI packaging/workflow self-checks (`bash -n`,
Python compilation, workflow guardrails and artifact selftest).

## Desktop (Windows 11 compatible and Linux) platform jobs

The workflow reads the contract in `desktop/BUILD.md` (Windows 11 + Linux desktop app under
`desktop/`, Python 3.11+ engine + PySide6 UI; the macOS SwiftUI app stays in `Sources/`).

- **Linux (`ubuntu-24.04`)**: runs the offline checks above (`privacy`, `packaging`, `capture`,
  `voice`, `read-only`, `control`, `workflows`), then installs the runtime and test packages
  listed in `desktop/BUILD.md` (`python3-gi`, GTK4, AT-SPI, Secret Service, X11/XTest, Xvfb,
  `dbus-x11`, `xauth`, `at-spi2-core`, base portal, PipeWire, Qt xcb/EGL libraries), installs
  `desktop/requirements-dev.txt`, and runs the canonical `desktop/scripts/test.sh -rs` under
  `dbus-run-session -- xvfb-run -a -s "-screen 0 1280x900x24"` with `QT_QPA_PLATFORM=offscreen`
  and provider keys removed. `AT_SPI_BUS_ADDRESS` is deliberately left unset so GTK/libatspi
  discover the accessibility bus through the fresh session bus and X display; the real
  AT-SPI/X11 fixture tests then run instead of skipping. It builds the Linux archive/`.deb`
  with the test `VERSION`, runs `desktop/scripts/verify-linux-package.sh` (archive layout,
  checksums, `--version`, `--self-check` inside a private session bus, `.deb` metadata/layout),
  and stages `desktop/dist/linux/Windwake-linux-x86_64.tar.gz` and the
  `windwake_*_amd64.deb` package.
- **Windows 11 compatible (`windows-2025`)**: installs `desktop/requirements-dev.txt` and
  `desktop/requirements-windows.txt`, runs `python -m pytest desktop/tests -q -rs` with
  `QT_QPA_PLATFORM=offscreen`, `WINDWAKE_DISABLE_HOTKEY=1` and provider keys removed
  (Windows adapter tests; interactive UIA Notepad checks skip unless a self-hosted interactive
  desktop is opted in), then runs
  `powershell -ExecutionPolicy Bypass -File desktop/scripts/package-windows.ps1`. The script
  verifies the zip layout itself and writes standard `<sha256>  <filename>` checksums; CI then
  verifies `desktop/dist/windows` with `scripts/check-ci-checksums.py`. It stages
  `desktop/dist/windows/Windwake-windows-x64.zip` and, when `ISCC.exe` is present, the
  generated `Windwake-Setup-*.exe` installer. GitHub's `windows-2025` runner is a
  Windows Server 2025 x64 image (Windows 11 compatible toolchain/target; it is not a
  Windows 11 client image; interactive desktop checks need a real Windows 11 machine).
- **macOS (`macos-26`, Apple Silicon)**: checks offline audits (including
  `scripts/check-readonly-offline.py`), Swift tests, voice session checks, pinned Afterquill
  speech bundle, release app, DMG and checksum verification as described below. The read-only
  script statically checks the safety boundaries on every platform and, when Swift is present
  (always on the macOS runner), compiles the real `OpenfallCore` sources with a temporary
  offline harness in a temp directory; the Linux runner without Swift still runs the static
  boundary checks and reports that the harness was skipped.

All three jobs stage artifacts with `scripts/ci-test-artifacts.py stage` (writing
`BUILD-INFO.txt` + `SHA256SUMS.txt`) only after their checks/builds succeed, then upload
internal staging artifacts. The separate `deliver` job runs only when all three succeed,
verifies each platform/arch/version/exact commit and checksums, and uploads the final
named `windwake-*` artifacts.

### macOS (Apple Silicon, `macos-26`)

1. Verify `arm64` runner and `git rev-parse HEAD` equals the exact `meta` commit; print
   `xcodebuild -version`, `swift --version`, `python3 --version`.
2. `scripts/check-privacy.sh`, `scripts/check-packaging-offline.sh`,
   `scripts/check-capture-offline.sh`, `scripts/check-voice-offline.sh`,
   `scripts/check-readonly-offline.py` (static boundary checks plus the Swift `OpenfallCore`
   harness).
3. `swift run OpenfallChecks` and `scripts/check-voice-session.sh` (provider keys unset).
4. Restore/build and verify the pinned transcription-only Afterquill speech bundle
   (`scripts/build-speech-helper.sh`, `scripts/verify-speech-bundle.sh --expected-arch arm64`).
5. `VERSION=<meta version> DIST_DIR=$GITHUB_WORKSPACE/dist WINDWAKE_SPEECH_DIR=.build/speech-bundle`
   run `scripts/build-app.sh` and `scripts/build-dmg.sh`.
6. Verify `dist/Windwake-<version>-arm64.dmg` and `dist/SHA256SUMS.txt` with
   `shasum -a 256 -c` and `hdiutil verify`.
7. Stage `Windwake-<version>-arm64.dmg` with `BUILD-INFO.txt` and `SHA256SUMS.txt`.

The DMG is an unsigned/ad-hoc or local-identity development build (CI runners have no
signing certificate); it is for owner testing, not notarized release distribution.

## Downloading and verifying PR test artifacts

1. Open the Pull Request on GitHub → **Checks** tab → the **CI** workflow run for the exact
   head commit shown on the PR → open the run summary.
2. Scroll to **Artifacts** and download:
   - `windwake-macos-arm64-<version>-<full-commit>` (unsigned DMG test build)
   - `windwake-windows-x64-<version>-<full-commit>` (Windows 11 compatible test package)
   - `windwake-linux-x64-<version>-<full-commit>` (Linux x64 test package)
   - `windwake-checksums-<version>-<full-commit>` (combined manifest + retrieval notes)
3. GitHub serves each artifact as a zip. Extract it; every platform artifact contains its
   deliverable(s), `BUILD-INFO.txt` (platform, arch, version, full commit, run id, event,
   `publish=false`) and `SHA256SUMS.txt` (standard `<sha256>  <filename>` lines).
4. Verify after extracting:
   - macOS: `shasum -a 256 -c SHA256SUMS.txt`
   - Linux / Windows Git Bash: `sha256sum -c SHA256SUMS.txt`
   - Windows 11 without Git Bash (PowerShell):
     `Get-FileHash -Algorithm SHA256 <file>` and compare with `SHA256SUMS.txt`
   - Any platform with Python: `python scripts/check-ci-checksums.py <extracted-dir>`
     (the script is in the repository at this exact commit).
5. To verify all platforms with the `windwake-checksums-...` artifact, keep each extracted
   platform artifact in its own folder (so its `SHA256SUMS.txt`/`BUILD-INFO.txt` are not
   overwritten), then copy the deliverable files into one folder alongside the combined
   `SHA256SUMS.txt` (which lists every deliverable by unique filename) and run
   `sha256sum -c SHA256SUMS.txt`, `shasum -a 256 -c SHA256SUMS.txt` or
   `python scripts/check-ci-checksums.py .`. The checksum artifact also contains
   `BUILD-INFO.txt` and `RETRIEVAL.txt`. Verifying each platform artifact in its own
   extracted folder with its own `SHA256SUMS.txt` is sufficient for owner testing.

### Retention and failure logs

- Final test artifacts (`windwake-macos-...`, `windwake-windows-...`,
  `windwake-linux-...`, `windwake-checksums-...`): **30 days** (`retention-days: 30`),
  enough for owner testing on the open PR. Download before expiry; re-running CI produces
  fresh artifacts for the current PR head.
- Internal staging artifacts (`staging-<platform>-<commit>`): 3 days; these are
  intermediate handoff to the gated `deliver` job, not owner-facing builds.
- Failure logs: `windwake-failure-logs-<platform>-<commit>` (and `...-deliver-...`) are
  uploaded only when that job fails (`if: failure()`), retained **14 days**, and contain
  `.ci-logs/*.log` with combined stdout/stderr for each logged step. The normal GitHub
  Actions job logs remain available as well.
- If any platform job fails, `deliver` is skipped by its gate and no final test artifacts
  are uploaded for that run.

## Manual test-only build (`workflow_dispatch`)

`ci.yml` can also be dispatched manually for test-only artifacts. On GitHub this requires
the workflow on the default branch or a branch dispatch via the API/CLI; the PR run itself
never depends on manual dispatch. Provide optional `version` (default `0.0.1-dev`); the
effective version appends `.<12-char commit>`. It runs the same three platform jobs and
gated delivery, writes the same `windwake-*` artifacts and never publishes. The existing
`release.yml` `workflow_dispatch` remains artifact-only (macOS only, `0.0.1-dev`) and was
not modified.

## Local reproduction and validation

```sh
# Workflow YAML syntax, read-only/no-secret/no-publish guardrails, retention/artifact labels
python3 -m pip install pyyaml   # PyYAML is required by the validator
python3 scripts/ci-check-workflows.py

# CI packaging/finalization + tamper/checksum rejection offline selftest
python3 scripts/ci-test-artifacts.py selftest

# Validate a downloaded artifact folder (or an extracted combined manifest folder)
python3 scripts/check-ci-checksums.py <extracted-artifact-dir>

# Logged command runner used by CI (logs to $CI_LOG_DIR or .ci-logs)
python3 scripts/ci-run-logged.py <name> -- <command> [args...]

# Offline checks
./scripts/check-privacy.sh
./scripts/check-packaging-offline.sh
./scripts/check-capture-offline.sh
./scripts/check-voice-offline.sh
python3 scripts/check-readonly-offline.py
python3 scripts/check-control-offline.py .
python3 scripts/check-workflows-offline.py .

# Desktop tests and packaging smoke checks
bash desktop/scripts/test.sh -rs
bash desktop/scripts/package-linux.sh
bash desktop/scripts/verify-linux-package.sh
# Windows PowerShell: see desktop/BUILD.md for pytest + package-windows.ps1 + checksum check
```

On macOS Apple Silicon additionally run `swift run OpenfallChecks`,
`./scripts/check-voice-session.sh`, `./scripts/build-app.sh` and `./scripts/build-dmg.sh`
with `VERSION=<version> DIST_DIR=dist WINDWAKE_SPEECH_DIR=.build/speech-bundle` as shown
in `.github/workflows/ci.yml`.

## Artifact packaging scripts (new, CI-owned)

- `scripts/ci-run-logged.py`: cross-platform command runner that streams combined
  stdout/stderr to `.ci-logs/<name>.log` while preserving the command exit code.
- `scripts/ci-test-artifacts.py`:
  - `stage`: copies built deliverables into a staging directory, writes `BUILD-INFO.txt`
    and `SHA256SUMS.txt`, rejects empty/reserved/symlinked/missing inputs, and self-verifies.
  - `finalize`: requires all three platforms; verifies metadata (schema, `publish=false`,
    platform, arch, version, exact commit), rejects unexpected/unlisted/symlinked/empty
    files, verifies every SHA-256, rebuilds final per-platform directories and combined
    checksum/retrieval files.
  - `selftest`: exercises success and tamper/mismatch/extra-file/symlink/traversal cases.
- `scripts/check-ci-checksums.py`: standalone cross-platform verifier for
  `SHA256SUMS.txt` folders (used by `deliver` and documented for owners).
- `scripts/ci-check-workflows.py`: PyYAML syntax check plus guardrail assertions for
  `ci.yml` and `release.yml` (triggers, permissions, exact-SHA checkout, gated delivery,
  artifact naming/retention, tag-only release publishing).

## Integration status and remaining gaps

- **Desktop implementation is present.** The `desktop/` tree (shared engine, Linux AT-SPI/X11/
  portal adapters, Windows UI Automation adapter, PySide6 UI, tests, packaging scripts,
  `requirements-dev.txt`, `requirements-windows.txt`) and the read-only Swift/desktop tooling
  are in this branch. The Linux/Windows jobs run the real suite and package outputs; the
  gated `deliver` job still refuses to deliver any final artifact if any platform job fails.
- **Read-only offline checks are wired.** `scripts/check-readonly-offline.py` runs on both
  Linux (static boundary checks; no Swift toolchain is installed there, so it reports the
  intentional static-only note) and macOS (`macos-26` has Swift, so it also compiles the real
  `OpenfallCore` sources with the offline harness). The Linux job also runs
  `scripts/check-control-offline.py` and `scripts/check-workflows-offline.py`. The script no
  longer contains host-specific Swift/compat paths, only adds the Linux linker flag on
  Linux, and mirrors the repository `Package.swift` macOS deployment target in its
  temporary harness manifest, so the same command is CI-portable.
- **Linux test/package contract confirmed:** `desktop/scripts/test.sh` is the canonical test
  entry point and CI calls it directly under `dbus-run-session` + `xvfb-run` with
  `QT_QPA_PLATFORM=offscreen`, provider keys removed, and `AT_SPI_BUS_ADDRESS` left unset
  (the old empty override suppressed real AT-SPI fixture execution). `package-linux.sh`
  creates `desktop/dist/linux/Windwake-linux-x86_64.tar.gz` and (when `dpkg-deb` exists)
  `windwake_<version>_amd64.deb`; it clears stale artifacts first. CI then runs
  `desktop/scripts/verify-linux-package.sh` to check checksums, archive layout, `--version`,
  `--self-check` inside a private session bus, and `.deb` metadata/layout before staging.
- **Windows package contract confirmed:** `desktop/scripts/package-windows.ps1` creates
  `desktop/dist/windows/Windwake-windows-x64.zip`, verifies the extracted
  `Windwake\Windwake.exe`/README/LICENSE layout, writes standard `<sha256>  <filename>`
  checksums, and writes the optional `Windwake-Setup-*.exe` only when Inno Setup (`ISCC.exe`)
  is installed. CI verifies `desktop/dist/windows` with `scripts/check-ci-checksums.py` before
  staging. Inno Setup is not installed by `ci.yml`, so the zip is the standard Windows test
  artifact; the installer path remains optional.
- **Runner and hardware limits:** `windows-2025` is GitHub's Windows Server 2025 x64 image
  used for Windows 11 compatible builds; interactive Notepad UI Automation tests require
  `WINDWAKE_TEST_REAL_WINDOWS=1` on a real interactive Windows 11 desktop. Linux real
  AT-SPI/X11 fixture tests run when the Xvfb/session bus exposes the accessibility bridge and
  otherwise skip with a reason; the private mock-portal tests always run. Linux CI installs
  the base `xdg-desktop-portal`; a desktop user needing real RemoteDesktop/GlobalShortcuts
  should install a backend such as `xdg-desktop-portal-gnome` as documented in
  `desktop/BUILD.md`.
- **macOS runner dependency:** `swift run OpenfallChecks` and the native DMG build require the
  Apple silicon `macos-26` runner; the Swift suite must compile and pass there for `deliver`
  to run. The Swift sources are owned by the shared macOS workstreams, and the full suite
  cannot be executed in a Linux workspace. Shared Linux/macOS static checks plus the
  read-only Swift harness are runnable locally.
- **No Windows/Linux publishing:** `release.yml` remains tag-only macOS publishing; Windows
  and Linux appear only as non-publishing PR/manual CI test artifacts. Do not add tag/release
  publishing or write permissions to `ci.yml`.
- **Workflow validator coupling:** `scripts/ci-check-workflows.py` asserts the platform job
  commands (including read-only/control/workflow checks, canonical `desktop/scripts/test.sh`,
  package smoke checks, Windows checksum verification), exact-SHA checkout, artifact
  names/retention, gated `deliver`, absence of secrets/writes/`pull_request_target`, and
  tag-only `release.yml` publishing. If you change commands or artifact paths in `ci.yml`,
  update its `required_runs`/`ordered_markers` and `docs/next-ci.md` together; run
  `python3 scripts/ci-check-workflows.py` locally.
- **Checksum manifest uniqueness:** the combined `windwake-checksums-...` `SHA256SUMS.txt`
  lists flat deliverable basenames; `finalize` rejects duplicate filenames across platforms.
  Keep platform output filenames distinct (`Windwake-<version>-arm64.dmg`,
  `Windwake-linux-x86_64.tar.gz` + `windwake_*_amd64.deb`, `Windwake-windows-x64.zip` +
  `Windwake-Setup-*.exe`).
- **No publishing from PR CI:** keep `ci.yml` on `pull_request`/test-only `workflow_dispatch`
  with `contents: read`; keep `release.yml` tag-only. Never merge, tag, release or update
  `main`/website from this flow.
- **Validation performed locally for this change:** PyYAML syntax parse and
  `scripts/ci-check-workflows.py` guardrail assertions, `scripts/ci-test-artifacts.py
  selftest`, Python compilation and shell syntax, all offline privacy/packaging/capture/voice/
  control/workflow checks, `scripts/check-readonly-offline.py` (static + Swift harness with the
  local Swift toolchain; static-only path verified with Swift absent), desktop pytest suite
  (`98 passed, 4 skipped` on this Ubuntu host), Linux package build plus
  `desktop/scripts/verify-linux-package.sh` smoke test. Native macOS Swift/DMG builds and
  Windows pytest/PyInstaller execution still require the GitHub runners; Windows package
  layout/checksum logic was reviewed and validated through the script/selftest path where
  possible on Linux.

## Official release flow (not run here)

`.github/workflows/release.yml` remains the tag-only official release flow: pushing a `v*`
tag builds the Apple Silicon DMG and publishes `Windwake-<version>-arm64.dmg` +
`SHA256SUMS.txt` via a GitHub Release; `workflow_dispatch` never publishes. No tag,
release workflow run, merge, push to `main`, PR merge, or deployment was performed for this
CI setup.
