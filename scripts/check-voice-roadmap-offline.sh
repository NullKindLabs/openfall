#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
bash -n "$root/scripts/check-voice-roadmap-offline.sh"
exec python3 "$root/scripts/check-voice-roadmap-offline.py"
