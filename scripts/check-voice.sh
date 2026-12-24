#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

wav="$tmp/open-calculator.wav"
say --file-format=WAVE --data-format=LEI16@16000 -o "$wav" "Open Calculator"

swift build --product Openfall
exe="$root/.build/debug/Openfall"
"$exe" --check-voice "$wav"

hex="/Applications/Hex.app/Contents/MacOS/hex"
if [[ -x "$hex" ]] && models="$("$hex" model list 2>/dev/null)"; then
  if printf '%s\n' "$models" | awk '
    {
      id = $1
      if (id == "*") id = $2
      if (id == "whisper_large_v3_turbo" || id == "parakeet_unified_en") {
        for (i = 1; i <= NF; i++) {
          if ($i == "installed" && (i == 1 || $(i - 1) != "not")) installed[id] = 1
        }
      }
    }
    END { exit !(installed["whisper_large_v3_turbo"] && installed["parakeet_unified_en"]) }
  '; then
    "$exe" --check-voice "$wav" --parakeet
  fi
fi
