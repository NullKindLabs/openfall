#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
python3 "$root/scripts/check-capture-offline.py" "$root"
