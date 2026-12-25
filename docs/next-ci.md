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

The Linux job also runs the CI packaging/workflow self-checks; macOS additionally runs the
native Swift test executable, voice session checks, Afterquill speech bundle build and DMG
packaging. The offline checks are run without provider API keys (`unset ...` before Swift
and packaging runs) and make no model/API calls.

## Desktop (Windows 11 compatible and Linux) platform jobs

The workflow reads the contract in `desktop/BUILD.md` (Windows 11 + Linux desktop app under
`desktop/`, Python 3.11+ engine + PySide6 UI; the macOS SwiftUI app stays in `Sources/`).

- **Linux (`ubuntu-24.04`)**: runs the Linux offline checks above, then installs the runtime
  and test packages listed in `desktop/BUILD.md` (`python3-gi`, GTK4, AT-SPI, Secret Service,
  X11/XTest, Xvfb, `dbus-x11`, `at-spi2-core`, portals, PipeWire, Qt xcb/EGL libraries),
  installs `desktop/requirements-dev.txt`, runs the desktop suite under
  `dbus-run-session -- xvfb-run -a -s "-screen 0 1280x900x24"` with
  `WINDWAKE_TEST_REAL_LINUX=1`, `AT_SPI_BUS_ADDRESS=` and offscreen Qt (provider keys
  removed), then runs `desktop/scripts/package-linux.sh` with the test `VERSION`. It stages
  `desktop/dist/linux/Windwake-linux-x86_64.tar.gz` and, when produced, the
  `windwake_*_amd64.deb` package.
- **Windows 11 compatible (`windows-2025`)**: installs `desktop/requirements-dev.txt` and
  `desktop/requirements-windows.txt`, runs `python -m pytest desktop/tests -q` with
  `QT_QPA_PLATFORM=offscreen` and provider keys removed (Windows adapter tests; interactive
  UIA Notepad checks skip unless a self-hosted interactive desktop is opted in), then runs
  `powershell -ExecutionPolicy Bypass -File desktop/scripts/package-windows.ps1`. It stages
  `desktop/dist/windows/Windwake-windows-x64.zip` and, when `ISCC.exe` is present, the
  generated `Windwake-Setup-*.exe` installer. GitHub's `windows-2025` runner is a
  Windows Server 2025 x64 image (Windows 11 compatible toolchain/target; it is not a
  Windows 11 client image; interactive desktop checks need a real Windows 11 machine).
- **macOS (`macos-26`, Apple Silicon)**: checks offline audits, Swift tests, voice session
  checks, pinned Afterquill speech bundle, release app, DMG and checksum verification as
  described below.

All three jobs stage artifacts with `scripts/ci-test-artifacts.py stage` (writing
`BUILD-INFO.txt` + `SHA256SUMS.txt`) only after their checks/builds succeed, then upload
internal staging artifacts. The separate `deliver` job runs only when all three succeed,
verifies each platform/arch/version/exact commit and checksums, and uploads the final
named `windwake-*` artifacts.

### macOS (Apple Silicon, `macos-26`)

1. Verify `arm64` runner and `git rev-parse HEAD` equals the exact `meta` commit; print
   `xcodebuild -version`, `swift --version`, `python3 --version`.
2. `scripts/check-privacy.sh`, `scripts/check-packaging-offline.sh`,
   `scripts/check-capture-offline.sh`, `scripts/check-voice-offline.sh`.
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

# Existing offline checks
./scripts/check-privacy.sh
./scripts/check-packaging-offline.sh
./scripts/check-capture-offline.sh
./scripts/check-voice-offline.sh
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

## Integration needs and unresolved dependencies

- **Desktop implementation is a sibling workstream.** This commit owns `.github/workflows/`
  and the new CI packaging scripts only; it does not commit `desktop/`. The workflow is wired
  to the contract in `desktop/BUILD.md` (`desktop/tests`, `desktop/scripts/package-linux.sh`,
  `desktop/scripts/package-windows.ps1`, `desktop/requirements-dev.txt`,
  `desktop/requirements-windows.txt`). Until those desktop files and the sibling worker's
  implementation/tests are present in the PR branch, the Linux/Windows jobs cannot build
  and the gated `deliver` job will correctly refuse to deliver any final artifacts. This is
  intentional: no checks are skipped, no placeholders are reported as builds, and failures
  produce `windwake-failure-logs-*` artifacts.
- **Contract details to confirm once the desktop worker lands:**
  - `desktop/scripts/package-linux.sh` must create `desktop/dist/linux/Windwake-linux-x86_64.tar.gz`
    (always) and produce the `.deb` as `windwake_*_amd64.deb` when `dpkg-deb` is available.
    The stage step includes matching `.deb` files automatically.
  - `desktop/scripts/package-windows.ps1` must create `desktop/dist/windows/Windwake-windows-x64.zip`
    (always); the optional `Windwake-Setup-*.exe` installer is staged automatically when
    Inno Setup (`ISCC.exe`) is installed on the runner. Inno Setup is not installed by
    `ci.yml`, so the zip is the standard Windows test artifact; install Inno Setup 6 in the
    Windows job if the installer is wanted for owner testing.
  - Linux tests need the `python3-gi` / AT-SPI packages from `desktop/BUILD.md`; CI sets
    `PYTHONPATH=desktop:/usr/lib/python3/dist-packages` so the `setup-python` 3.12
    interpreter can import system `gi` typelibs. If desktop packaging changes interpreter or
    dependency layout, update the Linux job and re-run the workflow validator.
  - Windows runner `windows-2025` is GitHub's Windows Server 2025 x64 image, used for
    Windows 11 compatible builds; interactive Notepad UI Automation tests require a real
    interactive Windows 11 session (`WINDWAKE_TEST_REAL_WINDOWS=1` on a self-hosted runner).
- **Workflow validator coupling:** `scripts/ci-check-workflows.py` asserts the platform job
  commands, exact-SHA checkout, artifact names/retention, gated `deliver` job, absence of
  secrets/writes/`pull_request_target`, and tag-only `release.yml` publishing. If you change
  commands or artifact paths in `ci.yml`, update its `required_runs`/`ordered_markers` and
  `docs/next-ci.md` together; run `python3 scripts/ci-check-workflows.py` locally.
- **Checksum manifest uniqueness:** the combined `windwake-checksums-...` `SHA256SUMS.txt`
  lists flat deliverable basenames; `finalize` rejects duplicate filenames across platforms.
  Keep platform output filenames distinct (`Windwake-<version>-arm64.dmg`,
  `Windwake-linux-x86_64.tar.gz` + `windwake_*_amd64.deb`, `Windwake-windows-x64.zip` +
  `Windwake-Setup-*.exe`).
- **No publishing:** do not add `push`/tag triggers, write permissions, secrets,
  `pull_request_target`, release/publish/deploy steps or PR comments to `ci.yml`. Keep
  `release.yml` tag-only; do not run tag/release workflows during PR testing. The PR stays
  open for owner testing; never merge, tag, release or update `main`/website from this flow.
- **Validation performed locally for this commit:** PyYAML syntax parse of both workflows,
  `scripts/ci-check-workflows.py` guardrail assertions, `scripts/ci-test-artifacts.py
  selftest`, meta version/SHA shell simulation for PR and manual dispatch, three-platform
  fake-artifact stage/finalize/verify flow, and Python compilation of the new scripts.
  Native macOS Swift/DMG build and Linux/Windows desktop pytest/package execution require
  GitHub runners once the desktop implementation is present; they were not run locally on
  this Linux host.

## Official release flow (not run here)

`.github/workflows/release.yml` remains the tag-only official release flow: pushing a `v*`
tag builds the Apple Silicon DMG and publishes `Windwake-<version>-arm64.dmg` +
`SHA256SUMS.txt` via a GitHub Release; `workflow_dispatch` never publishes. No tag,
release workflow run, merge, push to `main`, PR merge, or deployment was performed for this
CI setup.
