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

# WINDWAKE_CONFIG=debug (or legacy OPENFALL_CONFIG=debug) installs a build with the self-tests, for on-screen checks only.
config="${WINDWAKE_CONFIG:-${OPENFALL_CONFIG:-release}}"
swift build -c "$config" --product Openfall
bin="$(swift build -c "$config" --show-bin-path)"

build_dir="$root/.build"
app="$build_dir/Windwake.app"
exe="$app/Contents/MacOS/Openfall"
legacy_exe="$build_dir/Openfall.app/Contents/MacOS/Openfall"
mkdir -p "$build_dir"

stage=""
backup=""
cleanup() {
	local status=$?
	trap - EXIT
	if [[ -n "$backup" && -d "$backup" ]]; then
		if [[ -d "$backup/Windwake.app" && ! -e "$app" ]]; then
			mv "$backup/Windwake.app" "$app" || true
		fi
		if [[ -e "$backup/Windwake.app" ]]; then
			echo "warning: previous Windwake bundle remains at $backup/Windwake.app" >&2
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

stage="$(mktemp -d "$build_dir/.Windwake.stage.XXXXXX")"
staged_app="$stage/Windwake.app"
mkdir -p "$staged_app/Contents/MacOS" "$staged_app/Contents/Resources"
cp "$bin/Openfall" "$staged_app/Contents/MacOS/Openfall"
"$root/scripts/generate-icon.swift" "$staged_app/Contents/Resources/AppIcon.icns"

# Keep the existing local signing identity and CFBundleIdentifier so macOS preserves
# Accessibility permission, Keychain item ACLs, and UserDefaults across upgrades.
# A stable certificate identity is preferred. WINDWAKE_SIGN_IDENTITY (or legacy
# OPENFALL_SIGN_IDENTITY) may name a codesigning certificate, give its 40-character
# SHA-1 fingerprint, or be "-" to request an explicit ad hoc build. Without a
# configured identity, "Openfall Local Signing" is used when present; otherwise
# builds fall back to ad hoc so local test builds keep working.
signing_identity_fingerprint() {
	local wanted="$1"
	local listing
	listing="$({ security find-identity -p codesigning 2>/dev/null || true; })"
	printf '%s\n' "$listing" | awk -v wanted="$wanted" '
		{
			fp = $2
			if (length(fp) != 40 || fp !~ /^[0-9A-Fa-f]+$/) next
			line = $0
			sub(/^[^"]*"/, "", line)
			sub(/[[:space:]]+$/, "", line)
			sub(/"$/, "", line)
			if (line == wanted) { print fp; exit }
		}
	'
}

configured_identity="${WINDWAKE_SIGN_IDENTITY:-${OPENFALL_SIGN_IDENTITY:-}}"
identity=""
if [[ -n "$configured_identity" ]]; then
	if [[ "$configured_identity" == "-" ]]; then
		identity="-"
	elif [[ "$configured_identity" =~ ^[0-9A-Fa-f]{40}$ ]]; then
		identity="$configured_identity"
	else
		identity="$(signing_identity_fingerprint "$configured_identity")"
		if [[ -z "$identity" ]]; then
			echo "error: configured signing identity '$configured_identity' was not found; use a certificate name, a 40-character fingerprint, or '-' for ad hoc" >&2
			exit 1
		fi
	fi
else
	identity="$(signing_identity_fingerprint "Openfall Local Signing")"
fi
if [[ -z "$identity" ]]; then
	echo "warning: signing ad hoc; macOS will ask for Accessibility and Keychain access again after each rebuild. Run scripts/setup-signing.sh or set WINDWAKE_SIGN_IDENTITY for stable signing." >&2
	identity="-"
elif [[ "$identity" == "-" ]]; then
	echo "warning: signing ad hoc as configured; macOS will ask for Accessibility and Keychain access again after rebuilds" >&2
fi

speech_bin_matches_identity() {
	local bin="$1" expected="$2"
	if ! codesign --verify --strict "$bin" >/dev/null 2>&1; then
		return 1
	fi
	if [[ "$expected" == "-" ]]; then
		codesign -dv --verbose=2 "$bin" 2>&1 | grep -qx 'Signature=adhoc'
	elif [[ "$expected" =~ ^[0-9A-Fa-f]{40}$ ]]; then
		codesign --verify --strict -R "certificate leaf = H\"$expected\"" "$bin" >/dev/null 2>&1
	else
		codesign -dv --verbose=2 "$bin" 2>&1 | grep -qxF "Authority=$expected"
	fi
}

update_speech_manifest_hashes() {
	local manifest="$1"
	shift
	python3 - "$manifest" "$@" <<'PY'
import hashlib
import json
import os
import sys
import tempfile
from pathlib import Path

manifest_path = Path(sys.argv[1])
bundle_dir = manifest_path.parent
names = sys.argv[2:]
manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
binaries = manifest.get("binaries")
if not isinstance(binaries, dict):
    raise SystemExit("error: manifest.json missing binaries object")

for name in names:
    bin_path = bundle_dir / name
    entry = binaries.get(name)
    if not isinstance(entry, dict):
        raise SystemExit(f"error: manifest.json missing entry for '{name}'")
    h = hashlib.sha256()
    with bin_path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    entry["sha256"] = h.hexdigest()

fd, tmp_name = tempfile.mkstemp(prefix=".manifest.", dir=str(bundle_dir))
try:
    with os.fdopen(fd, "w", encoding="utf-8") as out:
        json.dump(manifest, out, indent=2)
        out.write("\n")
    os.chmod(tmp_name, 0o644)
    os.replace(tmp_name, manifest_path)
except Exception:
    try:
        os.unlink(tmp_name)
    except OSError:
        pass
    raise
PY
}

# Stage and verify the pinned, transcription-only Afterquill + Parakeet speech helper & workers
# (inside-out signing before signing $staged_app).
# Set WINDWAKE_SPEECH_DIR to reuse a prebuilt cached bundle (for example, in CI).
speech_dst="$staged_app/Contents/Resources/speech"
verify_args=(--require-parakeet)
if [[ "$(uname -s)" == "Darwin" ]]; then
	verify_args+=(--expected-arch arm64)
fi
if [[ -n "${WINDWAKE_SPEECH_DIR:-}" ]]; then
	speech_src="${WINDWAKE_SPEECH_DIR%/}"
	if [[ ! -d "$speech_src" || -L "$speech_src" ]]; then
		echo "error: WINDWAKE_SPEECH_DIR is missing or a symlink: $WINDWAKE_SPEECH_DIR" >&2
		exit 1
	fi
	if [[ ! -x "$root/scripts/verify-speech-bundle.sh" ]]; then
		echo "error: scripts/verify-speech-bundle.sh is missing or not executable" >&2
		exit 1
	fi
	# Verify the cached bundle BEFORE copying or re-signing so tampering is never masked.
	"$root/scripts/verify-speech-bundle.sh" "$speech_src" "${verify_args[@]}"
	rm -rf "$speech_dst"
	cp -R "$speech_src" "$speech_dst"
	resigned_bins=()
	for helper_bin in hewn whisper-cli hewn-whisper-helper sherpa-onnx-offline parakeet-cli parakeet-coreml-cli; do
		helper_path="$speech_dst/$helper_bin"
		[[ -f "$helper_path" ]] || continue
		if ! speech_bin_matches_identity "$helper_path" "$identity"; then
			codesign --force --sign "$identity" "$helper_path"
			codesign --verify --strict "$helper_path"
			resigned_bins+=("$helper_bin")
		fi
	done
	if (( ${#resigned_bins[@]} > 0 )); then
		update_speech_manifest_hashes "$speech_dst/manifest.json" "${resigned_bins[@]}"
	fi
	"$root/scripts/verify-speech-bundle.sh" "$speech_dst" "${verify_args[@]}"
elif [[ "${SKIP_SPEECH_BUNDLE:-0}" == "1" ]]; then
	echo "warning: SKIP_SPEECH_BUNDLE=1; local voice transcription will be unavailable in this bundle" >&2
elif [[ -x "$root/scripts/build-speech-helper.sh" && -x "$root/scripts/verify-speech-bundle.sh" ]]; then
	"$root/scripts/build-speech-helper.sh" --out "$speech_dst" --sign "$identity"
	"$root/scripts/verify-speech-bundle.sh" "$speech_dst" "${verify_args[@]}"
else
	echo "error: speech helper scripts missing (expected scripts/build-speech-helper.sh and scripts/verify-speech-bundle.sh); set WINDWAKE_SPEECH_DIR to a prebuilt bundle or SKIP_SPEECH_BUNDLE=1 for non-voice dev builds" >&2
	exit 1
fi

cat > "$staged_app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDisplayName</key>
	<string>Windwake</string>
	<key>CFBundleExecutable</key>
	<string>Openfall</string>
	<key>CFBundleIdentifier</key>
	<string>app.openfall.desktop</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon.icns</string>
	<key>CFBundleName</key>
	<string>Windwake</string>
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
	<string>Windwake listens to your spoken requests. Audio is transcribed on this Mac and is not sent to the cloud. Text from requests and read windows may be sent to your chosen AI provider.</string>
	<key>NSScreenCaptureUsageDescription</key>
	<string>When you explicitly switch from Accessibility-only to Screenshot, Live, or Adaptive mode, Windwake uses Screen Recording to capture your selected window, app, or display with exclusions. Audio is never recorded, optional replay video stays local on this Mac, and still frames are sent to your vision-capable AI provider only with explicit consent.</string>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
</dict>
</plist>
PLIST

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$staged_app/Contents/Info.plist"
plutil -lint "$staged_app/Contents/Info.plist" >/dev/null

codesign --force --sign "$identity" --identifier app.openfall.desktop "$staged_app"
codesign --verify --deep --strict --verbose=2 "$staged_app"

if [[ -e "$legacy_exe" ]]; then
	legacy_pids="$(/usr/sbin/lsof -t "$legacy_exe" 2>/dev/null || true)"
	if [[ -n "$legacy_pids" ]]; then
		echo "warning: legacy Openfall.app is running from $legacy_exe; quit it before testing Windwake.app" >&2
	fi
fi

pids=""
if [[ -e "$exe" ]]; then
	pids="$(/usr/sbin/lsof -t "$exe" 2>/dev/null || true)"
fi
if [[ -n "$pids" ]]; then
	pids="$(printf '%s\n' "$pids" | tr '\n' ' ')"
	echo "error: Windwake is running from $exe (PID(s): ${pids% }). Quit Windwake first; refusing to replace the app." >&2
	exit 1
fi

if [[ -e "$app" ]]; then
	backup="$(mktemp -d "$build_dir/.Windwake.previous.XXXXXX")"
	mv "$app" "$backup/Windwake.app"
fi

mv "$staged_app" "$app"
if [[ -n "$backup" ]]; then
	rm -rf "$backup"
	backup=""
fi
rm -rf "$stage"
stage=""
