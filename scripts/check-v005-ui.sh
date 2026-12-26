#!/usr/bin/env bash
# Offline v0.0.5 realtime UI/status verification (Linux-safe, no AppKit/SwiftUI).
# Compiles StatusPresentation with the dedicated Status and UI test suites, plus a parse sweep
# over the owned UI/presentation sources.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"

find_swiftc() {
  if [[ -n "${SWIFTC:-}" && -x "${SWIFTC}" ]]; then
    printf '%s\n' "${SWIFTC}"
    return 0
  fi
  local candidates=(
    "$root/../.tools/swift/usr/bin/swiftc"
    "$root/.tools/swift/usr/bin/swiftc"
  )
  local candidate
  for candidate in "${candidates[@]}"; do
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  command -v swiftc || {
    echo "FAIL swiftc not found (set SWIFTC to your Swift toolchain)" >&2
    return 1
  }
}

swiftc_bin="$(find_swiftc)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/windwake-v005-ui.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

owned=(
  Sources/Openfall/StatusPresentation.swift
  Sources/Openfall/VoiceRoutingPolicy.swift
  Sources/Openfall/AppModel.swift
  Sources/Openfall/QuickBar.swift
  Sources/Openfall/TaskPhase.swift
  Sources/Openfall/AgentCard.swift
  Sources/Openfall/AirflowRibbon.swift
  Sources/Openfall/WindwakeMark.swift
  Sources/Openfall/HomeWindow.swift
  Sources/Openfall/Panel.swift
  Sources/Openfall/SettingsPages.swift
)

# Syntax-only parse sweep for owned SwiftUI/AppKit sources (imports are not resolved).
"$swiftc_bin" -parse "${owned[@]}"

# Pure status/UI contracts compiled with Foundation only.
"$swiftc_bin" -swift-version 6 -o "$tmp/status-tests" \
  Sources/Openfall/StatusPresentation.swift Tests/StatusTests/WindwakeStatusTests.swift
"$tmp/status-tests"

# UI regression tests compile the real Foundation-only production helpers (no mirrored copies).
"$swiftc_bin" -swift-version 6 -o "$tmp/ui-tests" \
  Sources/Openfall/StatusPresentation.swift \
  Sources/Openfall/VoiceRoutingPolicy.swift \
  Sources/OpenfallCore/SpokenNameReconciler.swift \
  Tests/UITests/WindwakeUITests.swift
"$tmp/ui-tests" "$root"

echo "PASS v005 UI offline checks"
