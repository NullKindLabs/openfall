#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"

if [[ "$(uname -s)" != "Darwin" ]]; then
	echo "error: DMG packaging must run on macOS (got $(uname -s))" >&2
	exit 1
fi

build_dir="$root/.build"
app="$build_dir/Windwake.app"
exe="$app/Contents/MacOS/Openfall"
plist="$app/Contents/Info.plist"
icon="$app/Contents/Resources/AppIcon.icns"

if [[ ! -d "$app" ]]; then
	echo "error: missing app bundle at $app; build it first with scripts/build-app.sh" >&2
	exit 1
fi
if [[ ! -f "$exe" || ! -r "$exe" ]]; then
	echo "error: missing executable at $exe" >&2
	exit 1
fi
if [[ ! -f "$plist" ]]; then
	echo "error: missing Info.plist at $plist" >&2
	exit 1
fi

if [[ ! -f "$icon" || ! -s "$icon" ]]; then
	echo "error: missing app icon at $icon" >&2
	exit 1
fi

# Debug builds contain the self-test flag; release builds must not.
if grep -a -q -- '--check-agent-ui' "$exe"; then
	echo "error: $app is a debug build; build a release app with scripts/build-app.sh" >&2
	exit 1
fi

if ! codesign --verify --deep --strict --verbose=2 "$app"; then
	echo "error: code signature verification failed for $app" >&2
	exit 1
fi

/usr/bin/plutil -lint "$plist" >/dev/null
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" != "app.openfall.desktop" ]]; then
	echo "error: unexpected CFBundleIdentifier in $plist (expected preserved upgrade identity app.openfall.desktop)" >&2
	exit 1
fi
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")" != "Openfall" ]]; then
	echo "error: unexpected CFBundleExecutable in $plist (expected preserved executable Openfall)" >&2
	exit 1
fi
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$plist")" != "Windwake" ]]; then
	echo "error: unexpected CFBundleName in $plist (expected Windwake)" >&2
	exit 1
fi
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$plist")" != "Windwake" ]]; then
	echo "error: unexpected CFBundleDisplayName in $plist (expected Windwake)" >&2
	exit 1
fi
if ! /usr/libexec/PlistBuddy -c 'Print :NSScreenCaptureUsageDescription' "$plist" >/dev/null 2>&1; then
	echo "error: $plist must declare NSScreenCaptureUsageDescription for opt-in ScreenCaptureKit modes" >&2
	exit 1
fi

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
if [[ -z "$version" || "$version" == */* || "$version" == *[!0-9A-Za-z.+~-]* ]]; then
	echo "error: invalid CFBundleShortVersionString in $plist: '$version'" >&2
	exit 1
fi
if [[ -n "${VERSION:-}" ]]; then
	expected="${VERSION#v}"
	if [[ "$version" != "$expected" ]]; then
		echo "error: app version '$version' does not match VERSION '$expected'; rebuild with VERSION='$expected' scripts/build-app.sh" >&2
		exit 1
	fi
fi

archs="$(/usr/bin/lipo -archs "$exe")"
if [[ "$archs" != "arm64" ]]; then
	echo "error: expected an arm64-only Windwake executable, got '$archs'" >&2
	exit 1
fi

if [[ -n "${DIST_DIR:-}" ]]; then
	out_dir="$DIST_DIR"
else
	out_dir="$build_dir"
fi
mkdir -p "$out_dir"
out_dir="$(cd "$out_dir" && pwd -P)"
out="$out_dir/Windwake-$version-arm64.dmg"
sums="$out_dir/SHA256SUMS.txt"
rm -f "$sums"

tmp_dir=""
mountpoint=""
attached=0

cleanup() {
	local status=$?
	trap - EXIT
	if (( attached )); then
		hdiutil detach "$mountpoint" -quiet || hdiutil detach "$mountpoint" -force -quiet || true
		attached=0
	fi
	if [[ -n "$tmp_dir" && -d "$tmp_dir" ]]; then
		rm -rf "$tmp_dir" || true
	fi
	exit "$status"
}
trap 'exit 130' INT
trap 'exit 143' TERM
trap cleanup EXIT

tmp_dir="$(mktemp -d "$build_dir/.Windwake.dmg.XXXXXX")"
stage="$tmp_dir/stage"
mkdir -p "$stage"
ditto "$app" "$stage/Windwake.app"
ln -s /Applications "$stage/Applications"
tmp_dmg="$tmp_dir/Windwake-$version.dmg"

hdiutil create -volname "Windwake" -srcfolder "$stage" -ov -format UDZO "$tmp_dmg"
hdiutil verify "$tmp_dmg"

mountpoint="$tmp_dir/mnt"
mkdir -p "$mountpoint"
hdiutil attach "$tmp_dmg" -readonly -nobrowse -noautoopen -mountpoint "$mountpoint"
attached=1

if ! codesign --verify --deep --strict --verbose=2 "$mountpoint/Windwake.app"; then
	echo "error: code signature verification failed for Windwake.app inside the DMG" >&2
	exit 1
fi
if [[ "${ALLOW_MISSING_SPEECH_BUNDLE:-0}" == "1" ]]; then
	echo "warning: ALLOW_MISSING_SPEECH_BUNDLE=1; skipping bundled speech helper verification" >&2
elif [[ -x "$root/scripts/verify-speech-bundle.sh" ]]; then
	"$root/scripts/verify-speech-bundle.sh" "$mountpoint/Windwake.app/Contents/Resources/speech" --expected-arch arm64 --require-parakeet
else
	echo "error: scripts/verify-speech-bundle.sh is missing or not executable; cannot verify bundled speech helper inside DMG" >&2
	exit 1
fi
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$mountpoint/Windwake.app/Contents/Info.plist")" != "$version" ]]; then
	echo "error: mounted app version does not match $version" >&2
	exit 1
fi
if ! cmp -s "$exe" "$mountpoint/Windwake.app/Contents/MacOS/Openfall"; then
	echo "error: mounted app executable differs from $exe" >&2
	exit 1
fi
if ! cmp -s "$plist" "$mountpoint/Windwake.app/Contents/Info.plist"; then
	echo "error: mounted app Info.plist differs from $plist" >&2
	exit 1
fi
if ! cmp -s "$icon" "$mountpoint/Windwake.app/Contents/Resources/AppIcon.icns"; then
	echo "error: mounted app icon differs from $icon" >&2
	exit 1
fi
if [[ ! -L "$mountpoint/Applications" ]]; then
	echo "error: Applications link is missing from the DMG" >&2
	exit 1
fi
target="$(readlink "$mountpoint/Applications" || true)"
if [[ "$target" != "/Applications" ]]; then
	echo "error: Applications link points to '$target', expected '/Applications'" >&2
	exit 1
fi
if ( touch "$mountpoint/.windwake-write-test" ) >/dev/null 2>&1; then
	rm -f "$mountpoint/.windwake-write-test" 2>/dev/null || true
	echo "error: read-only DMG mount accepted a write" >&2
	exit 1
fi

hdiutil detach "$mountpoint" -quiet
attached=0

mv "$tmp_dmg" "$out"

shopt -s nullglob
for old in "$out_dir"/Windwake-*.dmg; do
	if [[ "$old" == "$out" ]]; then
		continue
	fi
	rm -f "$old"
done
shopt -u nullglob

rm -rf "$tmp_dir"
tmp_dir=""

size="$(stat -f %z "$out")"
(cd "$out_dir" && shasum -a 256 "${out##*/}" > SHA256SUMS.txt)
(cd "$out_dir" && shasum -a 256 -c SHA256SUMS.txt >/dev/null)
printf 'created %s\nsize %s bytes\n' "$out" "$size"
cat "$sums"
