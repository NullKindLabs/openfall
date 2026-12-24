#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"

build_dir="$root/.build"
app="$build_dir/Openfall.app"
exe="$app/Contents/MacOS/Openfall"
plist="$app/Contents/Info.plist"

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

# Debug builds contain the self-test flag; release builds must not.
if grep -a -q -- '--check-agent-ui' "$exe"; then
	echo "error: $app is a debug build; build a release app with scripts/build-app.sh" >&2
	exit 1
fi

if ! codesign --verify --deep --strict --verbose=2 "$app"; then
	echo "error: code signature verification failed for $app" >&2
	exit 1
fi

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
if [[ -z "$version" || "$version" == */* ]]; then
	echo "error: invalid CFBundleShortVersionString in $plist" >&2
	exit 1
fi

out="$build_dir/Openfall-$version-arm64.dmg"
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

tmp_dir="$(mktemp -d "$build_dir/.Openfall.dmg.XXXXXX")"
stage="$tmp_dir/stage"
mkdir -p "$stage"
ditto "$app" "$stage/Openfall.app"
ln -s /Applications "$stage/Applications"
tmp_dmg="$tmp_dir/Openfall-$version.dmg"

hdiutil create -volname "Openfall" -srcfolder "$stage" -ov -format UDZO "$tmp_dmg"
hdiutil verify "$tmp_dmg"

mountpoint="$tmp_dir/mnt"
mkdir -p "$mountpoint"
hdiutil attach "$tmp_dmg" -readonly -nobrowse -noautoopen -mountpoint "$mountpoint"
attached=1

if ! codesign --verify --deep --strict --verbose=2 "$mountpoint/Openfall.app"; then
	echo "error: code signature verification failed for Openfall.app inside the DMG" >&2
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

hdiutil detach "$mountpoint" -quiet
attached=0

mv "$tmp_dmg" "$out"

shopt -s nullglob
for old in "$build_dir"/Openfall-*.dmg; do
	if [[ "$old" == "$out" ]]; then
		continue
	fi
	rm -f "$old"
done
shopt -u nullglob

rm -rf "$tmp_dir"
tmp_dir=""

size="$(stat -f %z "$out")"
(cd "$build_dir" && shasum -a 256 "${out##*/}" > SHA256SUMS.txt)
printf 'created %s\nsize %s bytes\n' "$out" "$size"
cat "$build_dir/SHA256SUMS.txt"
