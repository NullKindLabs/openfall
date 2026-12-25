#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"

# VERSION names the release build (defaults to the current public version).
version="${VERSION:-0.0.1}"
version="${version#v}"
case "$version" in
	[0-9]*) ;;
	*)
		echo "error: VERSION must start with a digit (got '${VERSION:-}')" >&2
		exit 2
		;;
esac
case "$version" in
	*[!0-9A-Za-z.+~-]*)
		echo "error: VERSION contains unsupported characters: '$version'" >&2
		exit 2
		;;
esac

# OPENFALL_CONFIG=debug installs a build with the self-tests, for on-screen checks only.
config="${OPENFALL_CONFIG:-release}"
swift build -c "$config" --product Openfall
bin="$(swift build -c "$config" --show-bin-path)"

build_dir="$root/.build"
app="$build_dir/Openfall.app"
exe="$app/Contents/MacOS/Openfall"
mkdir -p "$build_dir"

stage=""
backup=""
cleanup() {
	local status=$?
	trap - EXIT
	if [[ -n "$backup" && -d "$backup" ]]; then
		if [[ -d "$backup/Openfall.app" && ! -e "$app" ]]; then
			mv "$backup/Openfall.app" "$app" || true
		fi
		if [[ -e "$backup/Openfall.app" ]]; then
			echo "warning: previous Openfall bundle remains at $backup/Openfall.app" >&2
		else
			rmdir "$backup" 2>/dev/null || true
		fi
	fi
	if [[ -n "$stage" && -d "$stage" ]]; then
		rm -rf "$stage" || true
	fi
	exit "$status"
}
trap 'exit 130' INT
trap 'exit 143' TERM
trap cleanup EXIT

stage="$(mktemp -d "$build_dir/.Openfall.stage.XXXXXX")"
staged_app="$stage/Openfall.app"
mkdir -p "$staged_app/Contents/MacOS" "$staged_app/Contents/Resources"
cp "$bin/Openfall" "$staged_app/Contents/MacOS/Openfall"
"$root/scripts/generate-icon.swift" "$staged_app/Contents/Resources/AppIcon.icns"

cat > "$staged_app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>Openfall</string>
	<key>CFBundleIdentifier</key>
	<string>app.openfall.desktop</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon.icns</string>
	<key>CFBundleName</key>
	<string>Openfall</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>0.0.1</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>26.0</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSMicrophoneUsageDescription</key>
	<string>Openfall listens to your spoken requests. Audio is transcribed on this Mac and is not sent to the cloud.</string>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
</dict>
</plist>
PLIST

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$staged_app/Contents/Info.plist"
plutil -lint "$staged_app/Contents/Info.plist" >/dev/null

# A fixed identity keeps the Accessibility permission across rebuilds; see scripts/setup-signing.sh.
identity="$(security find-identity -p codesigning | awk '/"Openfall Local Signing"/ {print $2; exit}')"
if [[ -z "$identity" ]]; then
	echo "warning: signing ad hoc; macOS will ask for Accessibility again after each rebuild" >&2
	identity="-"
fi
codesign --force --sign "$identity" "$staged_app"
codesign --verify --deep --strict --verbose=2 "$staged_app"

pids=""
if [[ -e "$exe" ]]; then
	pids="$(/usr/sbin/lsof -t "$exe" 2>/dev/null || true)"
fi
if [[ -n "$pids" ]]; then
	pids="$(printf '%s\n' "$pids" | tr '\n' ' ')"
	echo "error: Openfall is running from $exe (PID(s): ${pids% }). Quit Openfall first; refusing to replace the app." >&2
	exit 1
fi

if [[ -e "$app" ]]; then
	backup="$(mktemp -d "$build_dir/.Openfall.previous.XXXXXX")"
	mv "$app" "$backup/Openfall.app"
fi

mv "$staged_app" "$app"
if [[ -n "$backup" ]]; then
	rm -rf "$backup"
	backup=""
fi
rm -rf "$stage"
stage=""
