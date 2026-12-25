#!/usr/bin/env bash
# End-to-end voice check using Windwake's bundled Afterquill speech helper and whisper-cli worker.
# Requires a staged speech bundle (default `.build/speech-bundle` or `WINDWAKE_SPEECH_DIR`) and
# an installed speech model (default `whisper-small-q5_1`). Never invokes Hex or Parakeet.
#
# Usage:
#   scripts/check-voice.sh [--wav FILE] [--model ID] [--data-dir DIR]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"

wav=""
model_id="${WINDWAKE_SPEECH_MODEL:-whisper-small-q5_1}"
data_dir="${HEWN_DATA_DIR:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --wav) wav="$2"; shift 2 ;;
    --model) model_id="$2"; shift 2 ;;
    --data-dir) data_dir="$2"; shift 2 ;;
    *) echo "usage: $0 [--wav FILE] [--model ID] [--data-dir DIR]" >&2; exit 2 ;;
  esac
done

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

if [[ -z "$wav" ]]; then
  if ! command -v say >/dev/null 2>&1; then
    echo "error: no --wav supplied and macOS 'say' is unavailable on $(uname -s)" >&2
    exit 1
  fi
  wav="$tmp/open-calculator.wav"
  say --file-format=WAVE --data-format=LEI16@16000 -o "$wav" "Open Calculator"
fi

speech_dir="${WINDWAKE_SPEECH_DIR:-$root/.build/speech-bundle}"
if [[ ! -d "$speech_dir" ]]; then
  echo "error: missing staged speech bundle at $speech_dir; run scripts/build-speech-helper.sh first" >&2
  exit 1
fi
"$root/scripts/verify-speech-bundle.sh" "$speech_dir"

if [[ -z "$data_dir" ]]; then
  data_dir="$HOME/Library/Application Support/app.openfall.desktop/speech"
fi

# Direct helper transcription smoke check with stripped environment (zero Hex, zero network keys).
env -i \
  PATH="/usr/bin:/bin" \
  LC_ALL="C" \
  HOME="$data_dir" \
  TMPDIR="$tmp" \
  HEWN_DATA_DIR="$data_dir" \
  HEWN_WHISPER_CLI="$speech_dir/whisper-cli" \
  "$speech_dir/hewn" transcribe \
  --data-dir "$data_dir" \
  --wav "$wav" \
  --model "$model_id" \
  --lang auto \
  --json

# If Swift + macOS app target are available, also run the app's `--check-voice` preview smoke check
# with the staged speech bundle inside a built `.app` (prefers Windwake.app, falls back to Openfall.app).
if [[ "$(uname -s)" == "Darwin" ]] && command -v swift >/dev/null 2>&1; then
  swift build --product Openfall
  exe="$root/.build/debug/Openfall"
  if [[ -d "$root/.build/Windwake.app/Contents/Resources/speech" ]]; then
    "$root/.build/Windwake.app/Contents/MacOS/Openfall" --check-voice "$wav"
  elif [[ -d "$root/.build/Openfall.app/Contents/Resources/speech" ]]; then
    "$root/.build/Openfall.app/Contents/MacOS/Openfall" --check-voice "$wav"
  else
    echo "note: skipping app --check-voice (stage speech bundle into .app via build-app.sh first)" >&2
    echo "note: debug binary built at $exe" >&2
  fi
fi
