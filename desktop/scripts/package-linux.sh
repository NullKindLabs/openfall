#!/usr/bin/env bash
# Build the relocatable Linux desktop archive and (when dpkg-deb exists) a .deb.
# Outputs: desktop/dist/linux/Windwake-linux-x86_64.tar.gz, windwake_<ver>_amd64.deb, SHA256SUMS.txt
set -euo pipefail
DESKTOP="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="$(cd "$DESKTOP/.." && pwd)"
VERSION="${VERSION:-0.2.0}"
PYTHON="${PYTHON:-python3}"
ARCH="$(uname -m)"
case "$ARCH" in
  x86_64|amd64) BUNDLE="Windwake-linux-x86_64"; DEB_ARCH="amd64";;
  *) echo "error: package-linux.sh currently supports x86_64 only (got $ARCH)" >&2; exit 1;;
esac
BUILD="$DESKTOP/build/linux"
DIST="$DESKTOP/dist/linux"
STAGE="$BUILD/$BUNDLE"
VENDOR_CACHE="$DESKTOP/build/vendor-cache"
rm -rf "$STAGE" "$BUILD/deb" "$BUILD/icons"
mkdir -p "$STAGE/app" "$STAGE/icons" "$DIST" "$BUILD"
rm -f "$DIST/$BUNDLE.tar.gz" "$DIST"/windwake_*_amd64.deb "$DIST/SHA256SUMS.txt"

echo "Staging Windwake $VERSION for $BUNDLE"
cp -a "$DESKTOP/windwake_desktop" "$STAGE/app/"
find "$STAGE/app" -name '__pycache__' -type d -prune -exec rm -rf {} + 2>/dev/null || true
cp "$DESKTOP/README.md" "$STAGE/README.md"
[ -f "$ROOT/LICENSE" ] && cp "$ROOT/LICENSE" "$STAGE/LICENSE"

if [ -n "${WINDWAKE_VENDOR_DIR:-}" ] && [ -d "$WINDWAKE_VENDOR_DIR" ]; then
  echo "Using prebuilt vendor directory: $WINDWAKE_VENDOR_DIR"
  cp -a "$WINDWAKE_VENDOR_DIR" "$STAGE/vendor"
else
  if [ ! -d "$VENDOR_CACHE/PySide6" ] && [ ! -d "$VENDOR_CACHE/PySide6_Essentials" ]; then
    echo "Installing pinned Python runtime dependencies into vendor cache"
    rm -rf "$VENDOR_CACHE"
    "$PYTHON" -m pip install --disable-pip-version-check --no-compile --no-warn-script-location --target "$VENDOR_CACHE" -r "$DESKTOP/requirements.txt"
  else
    echo "Reusing vendor cache"
  fi
  cp -a "$VENDOR_CACHE" "$STAGE/vendor"
fi

echo "Rendering Highwind icons"
QT_QPA_PLATFORM=offscreen PYTHONPATH="$STAGE/vendor:$STAGE/app" "$PYTHON" "$DESKTOP/scripts/generate_icons.py" "$STAGE/icons" >/dev/null
cp -a "$STAGE/icons" "$BUILD/icons"
cp "$DESKTOP/scripts/windwake.desktop" "$STAGE/Windwake.desktop"

cat > "$STAGE/windwake" <<'LAUNCHER'
#!/bin/sh
# Windwake desktop launcher. Works from the extracted folder or via a symlink.
SELF="$0"
if command -v readlink >/dev/null 2>&1; then
  RESOLVED="$(readlink -f "$SELF" 2>/dev/null || true)"
  [ -n "$RESOLVED" ] && SELF="$RESOLVED"
fi
APP_DIR="$(CDPATH= cd -- "$(dirname -- "$SELF")" && pwd)"
APP_PYTHON="${WINDWAKE_PYTHON:-python3}"
EXTRA_PATH=""
for dir in /usr/lib/python3/dist-packages /usr/local/lib/python3/dist-packages /usr/lib/python3.*/dist-packages; do
  [ -d "$dir" ] && EXTRA_PATH="$EXTRA_PATH:$dir"
done
export PYTHONPATH="$APP_DIR/vendor:$APP_DIR/app$EXTRA_PATH${PYTHONPATH:+:$PYTHONPATH}"
# System PyGObject (AT-SPI/keyring) is matched to the system python3; Qt runs from vendor/.
exec "$APP_PYTHON" -m windwake_desktop "$@"
LAUNCHER
chmod +x "$STAGE/windwake"

echo "Creating $DIST/$BUNDLE.tar.gz"
tar -C "$BUILD" -czf "$DIST/$BUNDLE.tar.gz" "$BUNDLE"

if command -v dpkg-deb >/dev/null 2>&1; then
  echo "Building Debian package"
  DEB="$BUILD/deb"
  mkdir -p "$DEB/DEBIAN" "$DEB/opt/windwake" "$DEB/usr/bin" "$DEB/usr/share/applications"
  cp -a "$STAGE/." "$DEB/opt/windwake/"
  ln -s /opt/windwake/windwake "$DEB/usr/bin/windwake"
  cp "$DESKTOP/scripts/windwake.desktop" "$DEB/usr/share/applications/windwake.desktop"
  for size in 48 128 256; do
    mkdir -p "$DEB/usr/share/icons/hicolor/${size}x${size}/apps"
    cp "$BUILD/icons/windwake-${size}.png" "$DEB/usr/share/icons/hicolor/${size}x${size}/apps/windwake.png"
  done
  INSTALLED_KB="$(du -sk "$DEB/opt/windwake" | cut -f1)"
  cat > "$DEB/DEBIAN/control" <<CONTROL
Package: windwake
Version: $VERSION
Section: utils
Priority: optional
Architecture: $DEB_ARCH
Installed-Size: $INSTALLED_KB
Maintainer: NullKindLabs <noreply@nullkindlabs.dev>
Depends: python3 (>= 3.11), python3-gi, gir1.2-atspi-2.0, gir1.2-secret-1
Recommends: xdg-desktop-portal, xdg-desktop-portal-gnome, pipewire-bin | alsa-utils, libxtst6, libxcb-cursor0, libegl1, libgl1, libfontconfig1
Description: Windwake desktop assistant for Linux
 Voice or type a request, and Windwake opens apps and sites, reads window
 controls through AT-SPI, acts one verified step at a time, and asks before
 anything serious. Local or cloud AI provider selection, local speech,
 approvals, pause/stop and task progress.
CONTROL
  dpkg-deb --build --root-owner-group "$DEB" "$DIST/windwake_${VERSION}_${DEB_ARCH}.deb" >/dev/null
fi

(
  cd "$DIST"
  if [ -f "windwake_${VERSION}_${DEB_ARCH}.deb" ]; then
    sha256sum "$BUNDLE.tar.gz" "windwake_${VERSION}_${DEB_ARCH}.deb" > SHA256SUMS.txt
  else
    sha256sum "$BUNDLE.tar.gz" > SHA256SUMS.txt
  fi
)
echo "Packaged:"
ls -lh "$DIST"
