#!/usr/bin/env bash
set -euo pipefail
DESKTOP="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PYTHONPATH="$DESKTOP${PYTHONPATH:+:$PYTHONPATH}"
exec "${PYTHON:-python3}" -m windwake_desktop "$@"
