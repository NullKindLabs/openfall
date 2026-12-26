#!/usr/bin/env bash
# Smoke-test the packaged Linux archive and optional .deb without installing them
# or opening the GUI. Safe on headless/CI hosts with a session bus.
set -euo pipefail
DESKTOP="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="$(cd "$DESKTOP/.." && pwd)"
DIST="${1:-$DESKTOP/dist/linux}"
PYTHON="${PYTHON:-python3}"

TARBALL="$DIST/Windwake-linux-x86_64.tar.gz"
if [ ! -f "$TARBALL" ]; then
  echo "error: missing Linux package archive: $TARBALL" >&2
  exit 1
fi

cd "$ROOT"
"$PYTHON" scripts/check-ci-checksums.py "$DIST" >/dev/null

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
tar -xzf "$TARBALL" -C "$TMP"
PKG="$TMP/Windwake-linux-x86_64"

for required in \
  windwake \
  app/windwake_desktop/__main__.py \
  app/windwake_desktop/cli.py \
  icons/windwake-256.png \
  icons/windwake.png \
  Windwake.desktop \
  README.md \
  LICENSE; do
  if [ ! -f "$PKG/$required" ]; then
    echo "error: Linux package is missing $required" >&2
    exit 1
  fi
done
if [ ! -d "$PKG/vendor/PySide6" ]; then
  echo "error: Linux package is missing vendored PySide6" >&2
  exit 1
fi
if [ ! -x "$PKG/windwake" ]; then
  echo "error: Linux package launcher is not executable" >&2
  exit 1
fi
grep -q '^Exec=windwake$' "$PKG/Windwake.desktop" || {
  echo "error: Windwake.desktop does not launch windwake" >&2
  exit 1
}
grep -q '^Icon=windwake$' "$PKG/Windwake.desktop" || {
  echo "error: Windwake.desktop does not reference the windwake icon" >&2
  exit 1
}

version_output="$("$PKG/windwake" --version)"
case "$version_output" in
  "Windwake desktop "*) ;;
  *)
    echo "error: unexpected packaged --version output: $version_output" >&2
    exit 1
    ;;
esac

if command -v dbus-run-session >/dev/null 2>&1; then
  # AT-SPI introspection expects a session bus; headless CI hosts have none by default.
  # Redirect inside the session so D-Bus service activation output cannot mix with the JSON.
  dbus-run-session -- sh -c 'env -u AT_SPI_BUS_ADDRESS "$1" --self-check > "$2"' \
    _ "$PKG/windwake" "$TMP/self-check.json"
  "$PYTHON" - "$TMP/self-check.json" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    data = json.load(handle)
if data.get("platform", {}).get("adapter") != "linux":
    raise SystemExit("packaged --self-check did not select the Linux adapter")
if not isinstance(data.get("version"), str) or not data["version"]:
    raise SystemExit("packaged --self-check is missing a version")
capability_ids = {item.get("id") for item in data.get("capabilities", [])}
missing = {"control", "input", "observation", "hotkey"} - capability_ids
if missing:
    raise SystemExit(f"packaged --self-check is missing capabilities: {sorted(missing)}")
print("PASS packaged Linux archive smoke test")
PY
else
  echo "NOTE: dbus-run-session not found; skipped packaged --self-check (AT-SPI needs a session bus)"
  echo "PASS packaged Linux archive smoke test (version/checksums/layout)"
fi

shopt -s nullglob
debs=("$DIST"/windwake_*_amd64.deb)
if [ "${#debs[@]}" -eq 0 ]; then
  echo "NOTE: no .deb present (dpkg-deb unavailable when packaging); skipped Debian package checks"
elif [ "${#debs[@]}" -gt 1 ]; then
  echo "error: multiple .deb files in $DIST: ${debs[*]}" >&2
  exit 1
elif ! command -v dpkg-deb >/dev/null 2>&1; then
  echo "NOTE: dpkg-deb not found; skipped Debian package field checks"
else
  deb="${debs[0]}"
  [ "$(dpkg-deb --field "$deb" Package)" = "windwake" ] || {
    echo "error: .deb Package is not windwake" >&2
    exit 1
  }
  [ "$(dpkg-deb --field "$deb" Architecture)" = "amd64" ] || {
    echo "error: .deb Architecture is not amd64" >&2
    exit 1
  }
  depends="$(dpkg-deb --field "$deb" Depends)"
  for dep in python3 python3-gi gir1.2-atspi-2.0 gir1.2-secret-1; do
    case "$depends" in
      *"$dep"*) ;;
      *)
        echo "error: .deb Depends is missing $dep" >&2
        exit 1
        ;;
    esac
  done
  contents="$(dpkg-deb --contents "$deb")"
  for path in \
    opt/windwake/windwake \
    usr/bin/windwake \
    usr/share/applications/windwake.desktop \
    usr/share/icons/hicolor/256x256/apps/windwake.png; do
    case "$contents" in
      *"$path"*) ;;
      *)
        echo "error: .deb is missing $path" >&2
        exit 1
        ;;
    esac
  done
  echo "PASS Linux .deb layout and metadata checks"
fi
