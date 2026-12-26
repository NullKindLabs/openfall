# Desktop control follow-up: file drops and verified undo

Follow-up to commit `57064b8` on `feat/windwake-next`. It addresses the two gaps called out in
[`docs/next-control.md`](next-control.md):

- file drag/drop is no longer only an unsupported gap: there is an explicit, user-confirmed local
  file copy/move with validated paths and accessible Finder targets across allowed windows;
- verified undo now also covers reliably reversible checkbox toggles and selected window state
  changes, while still refusing to claim arbitrary undo.

No shared integration files (`AppModel`, `QuickBar`, `Panel`, `HomeWindow`, `AgentCard`,
`SettingsPages`, `Tests/OpenfallCoreTests/main.swift`) were edited. This document lists the wiring
still needed for the feature to be reachable from the UI and registered in the test executable.

## What changed

### 1. Safe user-confirmed file drop

A file drop is **never** a model step. `AgentStep` and `AgentPrompt` were not extended with paths,
coordinates, drags or file operations. A caller supplies an explicit source file URL, source
point, destination folder URL, destination point and operation (`move` or `copy`, default `copy`).
Both points are resolved through Accessibility into unique controls inside validated allowed
windows.

Owned files touched:

- `Sources/OpenfallCore/AgentTypes.swift`
  - `ControlFileReference` (explicit local URL plus standardized path/name).
  - `ControlWindowIdentity` (app, bundle ID, pid, AX window title, AX frame, blocked flag).
  - `ControlFileDropTarget` (point, `PointerTarget`, window identity, `matchCount`).
  - `ControlFileDrop` (source file, destination folder, source/destination targets, operation,
    summary and explicit `confirmationPrompt`).
  - `ControlFileDropOperation` (`.move`, `.copy`).
  - `ControlFileDropGate` (monotonic ticket that is invalidated by cancel/takeover/stop).
- `Sources/OpenfallCore/AgentPolicy.swift`
  - `ControlFilePolicy` pure rules:
    - trusted roots default to the user's `Desktop`, `Documents`, `Downloads`, `Pictures`, `Movies`
      and `Music`; custom roots can be supplied to the pure API for tests;
    - lexical normalization rejects relative paths, `..`, control/NUL characters, hidden path
      components and excluded components (`Library`, `Keychains`, `Applications`, `System`,
      `private`, `Volumes`, `Network`, `Trash`);
    - sensitive names/extensions/credential files are refused (passwords, keys, `.pem`, `.p12`,
      keychains, `.env`, `.app`, scripts/bundles/packages, SSH key names, and similar);
    - file drops are limited to Finder (`fileManagerApps`); blocked and excluded apps/windows are
      refused;
    - source and destination must be unique (`matchCount == 1`), have usable frames containing the
      point, match their window/app/pid, be non-text/non-secure and use drop-safe AX roles;
    - source control label must match the explicit file name (or Finder's hidden-extension stem);
      destination control label (or window title plus content role) must match the explicit folder;
    - same folder, no-op source/destination and destination-inside-source are refused.
  - `AgentPolicy.judgeFileDrop(_:granted:pointerArmed:home:trustedRoots:)` returns `.refuse` for any
    structural problem and **always** `.confirm(prompt)` for a structurally valid drop, regardless of
    `Approvals.pointer`/`approvals.everyday`. Pointer control must be armed.
- `Sources/Openfall/DesktopWorld.swift`
  - `fileDropTarget(at:allowedApps:)` resolves a point across eligible on-screen windows using
    CG window-owner metadata only (no `kCGWindowName` and no pixels), rejects points off active
    displays, covering apps, overlapping allowed windows, blocked/excluded windows and non-unique
    controls. It finds the exact AX window by title/frame and counts exact role/label/frame matches
    in that window; anything other than one match is ambiguous and refused.
  - `beginFileDrop()`, `cancelPendingFileDrop()`, `fileDropIsCurrent(_:)` manage the cancellation
    ticket. `takeOverPointer()`, `end()`, `restore()`, `begin(with:...)` and controller stop/new-task
    cleanup cancel the ticket.
  - `performFileDrop(_:ticket:)` re-checks Accessibility, secure input, pointer takeover, ticket
    validity and the pure policy; revalidates the targets' windows/controls (including `AXURL` when
    Finder exposes it); checks the filesystem again (no symlinks in the path, one regular readable
    file, existing plain writable folder, no existing destination name, no bundled/package file);
    then performs `FileManager.moveItem` or `copyItem`. It never uses the pasteboard or synthesizes
    a mouse drag event.
- `Sources/Openfall/AgentController.swift`
  - `confirmFileDrop: ((String) async -> Bool)?` — defaults to `nil` (decline). File drops do not
    proceed without this hook being wired by the UI.
  - `dropFile(_:from:to:at:operation:) async -> ControlOutcome` — validates pointer enablement,
    Accessibility and targets, builds the `ControlFileDrop`, calls `AgentPolicy.judgeFileDrop`,
    obligatorily asks `confirmFileDrop` with the full prompt, re-checks stop/takeover/cancellation
    ticket, then calls `world.performFileDrop`. It cancels the ticket on refusal, completion or
    error. While a task is active, both targets must be in `loop.grantedApps`; when idle they only
    need to be eligible allowed Finder windows.
  - `AgentLoop.grantedApps` now exposes the task's allowed app set for that file-drop check and is
    updated when a task approves an app.

Safety invariants for file drops:

- explicit source and destination (URLs and explicit pointer points) — no inferred paths;
- always user-confirmed; confirmation prompt shows operation, source path, destination path, app
  and window titles, and says files on disk will change;
- no pasteboard use and no synthesized drag; files are copied/moved directly only after every check;
- blocked/excluded apps, sensitive/secure/text targets, ambiguous targets/windows, untrusted paths,
  symlinks, packages, collisions and cross-checks against changed targets are refused;
- stop, task end/new task or pointer takeover invalidates the drop ticket. Because validation and
  the filesystem call run synchronously on the main actor after the confirmation, a cancellation
  observed before commit prevents any mutation. Once `FileManager` starts the OS copy/move, the
  operation can no longer be interrupted; no rollback is claimed.

### 2. Verified undo for checkboxes and supported window states

- `Sources/OpenfallCore/AgentTypes.swift`
  - `ControlCheckboxState` normalizes `1/0`, `true/false`, `on/off`, `yes/no`, `checked/unchecked`;
    unknown/mixed values are not undoable.
  - `ControlUndoRules.checkboxChange` records only a non-secure checkbox click whose post-action
    screen has exactly one remaining non-secure checkbox with the same label and a different
    readable boolean state.
  - `ControlWindowSnapshot`, `ControlWindowUndo` (`.restoreMinimized`, `.switchBack`,
    `.restoreFrame`), `ControlWindowCommandResult`, and `AgentWindowUndoWorld` protocol.
- `Sources/OpenfallCore/AgentLoop.swift`
  - `UndoEntry` keeps existing `.text` and `.scroll` cases and adds `.checkbox` and `.window`.
  - `.click` on a checkbox records a checkbox undo only when `ControlUndoRules.checkboxChange`
    verifies a unique, readable state change.
  - `undoLast()` handles checkbox entries by re-observing, requiring exactly one matching
    non-secure checkbox in the expected current state, clicking it, re-observing and verifying the
    previous state before removing the entry and reporting success.
  - Window entries go through `AgentWindowUndoWorld.restoreWindowChange`; worlds without that
    conformance refuse instead of claiming undo.
  - Added `recordWindowUndo(_:)` for controller-driven window commands. The same in-memory cap of
    16 entries applies and is cleared by new task/`clear()`.
- `Sources/Openfall/DesktopWorld.swift`
  - `performWindowCommand` keeps its existing String return API and now delegates to
    `performWindowCommandResult`, storing an undo entry only when reliably reversible. The
    controller consumes it with `consumeLastWindowUndo()`.
  - Window switch undo is recorded only when both old and new windows have unique title+frame
    identities and the switch is verified.
  - Minimize undo is recorded only for a uniquely identifiable window, and restore verifies that the
    same window is currently minimized before unminimizing and re-raising it.
  - Fallback resize zoom undo records the previous frame and restores it through Accessibility only
    when the resized window is uniquely identified and the restored frame verifies. Native zoom
    button behavior is intentionally **not** recorded because apps may toggle full screen or a
    saved frame differently.
  - `restoreWindowChange` re-verifies app/running process/blocked policy, exact window identity
    (title + frame within tolerance), current window state (front window for a switch-back,
    minimized for restore, current resized frame for frame restore) and verifies the post-action
    state; failures refuse and keep the undo entry.
  - `Sources/Openfall/ControlViews.swift` undo accessibility hint now explicitly says only verified
    typed entries, scrolls, checkbox toggles or supported window changes are reversible.

Unchanged undo scope: only non-submit typed text, scrolls, checkbox clicks and the supported window
changes above. Submits, arbitrary clicks, pointer drags, file drops, native zoom and unsupported
window actions are never claimed as undoable. The UI summary (`nextUndoSummary`) names the exact
next reversible action and the stack stays in memory only.

## Wiring needs (shared files intentionally untouched)

1. **`Sources/Openfall/AppModel.swift`** (or wherever `AgentController` is wired):
   - Wire `agent.confirmFileDrop` to a real, explicit confirmation UI (sheet/alert) that presents
     the prompt string verbatim (it already contains operation, source path, destination path and
     window titles) and returns `true` only on an affirmative click. Leaving it `nil` is safe: file
     drops refuse with “no confirmation prompt is wired” and nothing changes on disk.
   - Existing `confirmPointerAction` wiring remains for guarded pointer drags/unnamed spots; do not
     auto-approve either hook.
2. **Optional UI entry point** (shared `Panel`/`HomeWindow`/`ControlCenterView` host):
   - File drops are reachable programmatically through
     `agent.dropFile(sourceURL, from: sourcePoint, to: folderURL, at: destinationPoint, operation:)`.
     Add a user action (for example a toolbar/context action while pointer control is on) that
     collects the explicit URLs/points and calls it; no `AgentPrompt`/model change is needed.
   - `ControlCenterView`/`ControlSettingsSection` need no new setting: pointer control is the
     existing gate and file drops are always confirmed. The existing undo button already displays
     `nextUndoSummary`; no new state case was added to `AgentLoop.State`.
3. **`Tests/OpenfallCoreTests/main.swift`**:
   - Ensure the suite is registered after `AgentTests` (if the integrator has not already
     done so):
     `try await ControlTests().all()`
   - `ControlTests` now includes `fileDropPolicy()` and `checkboxAndWindowUndo()` in addition to
     the existing methods. `ControlTestWorld` conforms to `AgentWindowUndoWorld` for offline window
     undo tests; no Accessibility, AppKit or real file operations are used.
4. **Offline checker (optional integrator follow-up)**:
   - `scripts/check-control-offline.py` was left untouched because it is not an implementation
     file. It still passes and checks the existing invariants, but it does not mirror the new file
     drop policy or checkbox/window undo cases; the new offline coverage is in
     `Tests/OpenfallCoreTests/ControlTests.swift`.
   - Existing `scripts/check-privacy.sh` still passes; no new capture, pasteboard or network use
     was introduced.

## Verification

Run offline in this Linux workspace:

```sh
python3 scripts/check-control-offline.py
bash scripts/check-privacy.sh
```

Both pass. The Swift test suite was not compiled or executed here because this workspace has no
Swift toolchain; `Tests/OpenfallCoreTests/ControlTests.swift` and the macOS 26 AppKit files still
need the integrator's macOS build/test run with `ControlTests` registered in `main.swift`.

New offline coverage in `ControlTests.swift`:

- `fileDropPolicy()`: valid cross-window Finder copy/move confirmation prompt and paths; pointer
  gate; granted apps; trusted-root path rejection (`/tmp`, `Library`, hidden `.ssh`, sensitive
  `.pem`, same-folder no-op); ambiguous `matchCount`, secure/text/role/label/window-title/sensitive
  mismatches; blocked Terminal and non-Finder Mail refusal; same-point refusal; pure path
  normalization/sensitivity and cancellation gate invalidation.
- `checkboxAndWindowUndo()`: checkbox click undo restores the prior state and verifies it; refusal
  when changed by hand; no undo recorded for duplicate labels; pure checkbox state/matching rules;
  window minimize undo through `AgentWindowUndoWorld`; refusal keeps the entry on restore failure;
  unusable same-window switch-back is not recorded; window undo summaries.
- Existing control, pause/steering, dwell, numbering, voice parser and text/scroll undo tests
  remain intact.

## Remaining limitations and honest gaps

- **File drop UI is not wired**: there is no end-user file-drop surface in the shared app UI yet;
  only the controller/world API and confirmation hook exist. `confirmFileDrop` is required.
- **Finder only, single regular file**: folders, bundles/packages, applications, aliases/symlinks,
  cloud/Finder-tag or network volumes outside the trusted roots, hidden files and sensitive
  directories are refused. Only `Desktop`, `Documents`, `Downloads`, `Pictures`, `Movies` and
  `Music` under the user's home are trusted by default. Multi-file drops and overwrite/replace
  prompts are not implemented (existing destination names are refused).
- **Direct filesystem action, not a synthetic drag**: to keep the existing no-pasteboard and
  no-raw-drag safety properties, the drop is executed with `FileManager` after explicit
  confirmation; no mouse-drag gesture or pasteboard payload is created. It does not emulate a
  target app's own drop validation beyond the validated Finder target.
- **Cancellation boundary**: stop, takeover, new task and finish invalidate the ticket and cancel
  before validation completes or before the filesystem mutation starts. Once a synchronous
  `FileManager` copy/move begins it cannot be interrupted or rolled back. Cross-volume moves may be
  slower and are governed by the same pre-commit checks. A filesystem race after the final check and
  before the OS operation is minimized but not atomic against external changes.
- **Target visibility**: both source and destination controls must be on active displays, visible
  and uniquely matched in on-screen non-overlapping eligible windows. Covered windows, duplicate
  titles/frames or multiple matching controls are refused; spaces/desktops not currently active are
  not searched. Finder `AXURL` is checked when exposed; if Finder omits it, role/label/window/frame
  and path checks still apply.
- **Window undo scope**: only minimize restoration, switch-back between uniquely identified
  windows, and fallback Accessibility frame restore are recorded. Native zoom-button zoom, window
  moves by the user, closed/recreated windows, duplicate-title+frame windows and non-AX apps are
  refused rather than guessed. Resume/zoom state in apps is app-specific and not assumed.
- **Checkbox undo scope**: only clicks through `AgentLoop` on a single non-secure checkbox with a
  unique label and a readable boolean value are recorded and verified. Checkboxes toggled by
  pointer gestures/controller commands, radio buttons, mixed/tri-state values, labels duplicated
  after the click, and submit/other side effects are not claimed. If another actor changes the
  value or the click does not verifiably restore the prior state, undo refuses and keeps the entry;
  it never blindly toggles again.
- **Arbitrary undo is still not supported**: file drops, pointer gestures, drags, submits, native
  zoom and unsupported window changes are not recorded or claimed. The stack is capped at 16 and
  exists only in memory for the current task/clear cycle.
- **No Swift compile/live run here**: Swift sources were checked statically and by the existing
  Python/privacy gates only; `ControlTests` registration remains an integrator task as noted in
  `docs/next-control.md`.
