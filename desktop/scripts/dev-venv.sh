#!/usr/bin/env bash
# Create a Linux development venv that can import system PyGObject (AT-SPI/Secret)
# and install the pinned Python dependencies. Usage: scripts/dev-venv.sh /path/to/venv
set -euo pipefail
DESKTOP="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENV="${1:-$DESKTOP/.venv}"
PYTHON="${PYTHON:-python3}"
if [ ! -x "$VENV/bin/python" ]; then
  if ! "$PYTHON" -m venv --system-site-packages "$VENV" 2>/dev/null; then
    "$PYTHON" -m venv --system-site-packages --without-pip "$VENV"
    curl -fsSL https://bootstrap.pypa.io/get-pip.py -o "$VENV/get-pip.py"
    "$VENV/bin/python" "$VENV/get-pip.py"
    rm -f "$VENV/get-pip.py"
  fi
fi
"$VENV/bin/python" -m pip install --upgrade pip >/dev/null
"$VENV/bin/python" -m pip install -r "$DESKTOP/requirements-dev.txt"
echo "Ready: $VENV/bin/python"
