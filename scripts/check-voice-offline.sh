#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
bash -n "$root/scripts/build-speech-helper.sh"
bash -n "$root/scripts/verify-speech-bundle.sh"
bash -n "$root/scripts/check-voice.sh"
bash -n "$root/scripts/check-voice-session.sh"
bash -n "$root/scripts/check-voice-offline.sh"
bash -n "$root/scripts/check-voice-roadmap-offline.sh"
echo "PASS bash -n syntax checks for all speech scripts"
python3 "$root/scripts/check-voice-offline.py"
exec python3 "$root/scripts/check-voice-roadmap-offline.py"
