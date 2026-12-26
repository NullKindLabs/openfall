#!/usr/bin/env bash
# Verify a staged Windwake local speech bundle directory (`Contents/Resources/speech`).
#
# Checks:
#   - Required files exist as regular non-symlink files: whisper-cli, LICENSES.txt, manifest.json (and hewn unless standaloneWhisperOnly: true)
#   - Optional hewn-whisper-helper, sherpa-onnx-offline, parakeet-cli, parakeet-coreml-cli, if present, pass identical checks
#   - Executables are non-empty, executable, and not group/other-writable
#   - No model weights or llama-completion / llama-cli binaries are bundled
#   - manifest.json pins match expected Afterquill/whisper.cpp commits and binary SHA-256 checksums
#   - On macOS: arm64 arch, only /System/ and /usr/lib/ linked, no LC_RPATH, minos <= 26.0, codesign
#   - On Linux: ldd resolves all deps from system library directories only
#
# Usage:
#   scripts/verify-speech-bundle.sh <bundle_dir> [--expected-arch arm64|x86_64]
#                                   [--skip-codesign] [--skip-relocation]
set -euo pipefail

readonly EXPECTED_AFTERQUILL_COMMIT="239b15ed9c092bc8967129fcafaa9145851d11b5"
readonly EXPECTED_AFTERQUILL_TAR_SHA="24ea61d9fd631f47a38a9f1539e63140926df66173e375fc3c706eab1411c803"
readonly EXPECTED_WHISPER_COMMIT="96ec4d9823e9d0211944172da35f9f29134af990"
readonly EXPECTED_WHISPER_TAR_SHA="4d46e659151f31535b3947e322a58b0c604d3cbe93dfb284294e989a19d25ad7"

if [[ $# -lt 1 ]]; then
  echo "usage: $0 <bundle_dir> [--expected-arch ARCH] [--skip-codesign] [--skip-relocation]" >&2
  exit 2
fi

BUNDLE_DIR="$1"
shift

EXPECTED_ARCH=""
SKIP_CODESIGN=0
SKIP_RELOCATION=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --expected-arch) EXPECTED_ARCH="$2"; shift 2 ;;
    --skip-codesign) SKIP_CODESIGN=1; shift ;;
    --skip-relocation) SKIP_RELOCATION=1; shift ;;
    *) echo "error: unknown option '$1'" >&2; exit 2 ;;
  esac
done

fail() {
  echo "error: $1" >&2
  exit 1
}

[[ -d "$BUNDLE_DIR" && ! -L "$BUNDLE_DIR" ]] || fail "speech bundle directory is missing or a symlink: $BUNDLE_DIR"

# Reject forbidden artifacts (weights, rewrite worker, stray symlinks).
while IFS= read -r -d '' entry; do
  name="$(basename "$entry")"
  [[ ! -L "$entry" ]] || fail "symlink is forbidden inside speech bundle: $name"
  case "$name" in
    llama-completion|llama-cli|llama-server)
      fail "non-transcription worker '$name' must not be bundled"
      ;;
    *.bin|*.gguf|*.ggml|*.safetensors|*.pt|*.pth|*.onnx|*.mlmodelc|*.mlpackage|*.nemo)
      fail "model weight '$name' must not be bundled"
      ;;
  esac
done < <(find "$BUNDLE_DIR" -mindepth 1 -print0)

# Validate regular files, permissions, and exact SHA-256 checksums against manifest.json.
python3 - "$BUNDLE_DIR" \
  "$EXPECTED_AFTERQUILL_COMMIT" "$EXPECTED_AFTERQUILL_TAR_SHA" \
  "$EXPECTED_WHISPER_COMMIT" "$EXPECTED_WHISPER_TAR_SHA" \
  "$EXPECTED_ARCH" <<'PY'
import hashlib
import json
import os
import stat
import sys
from pathlib import Path

bundle = Path(sys.argv[1])
exp_aq_commit, exp_aq_sha, exp_wh_commit, exp_wh_sha, exp_arch = sys.argv[2:]

def fail(msg):
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)

def sha256_of(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

def check_regular(path: Path, executable: bool) -> None:
    try:
        st = os.lstat(path)
    except OSError:
        fail(f"missing required file: {path.name}")
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        fail(f"not a regular non-symlink file: {path.name}")
    if st.st_size <= 0:
        fail(f"file is empty: {path.name}")
    mode = stat.S_IMODE(st.st_mode)
    if mode & 0o022:
        fail(f"file is group/other-writable ({oct(mode)}): {path.name}")
    if executable and (mode & 0o111) == 0:
        fail(f"binary is not executable ({oct(mode)}): {path.name}")

manifest_path = bundle / "manifest.json"
licenses_path = bundle / "LICENSES.txt"
check_regular(manifest_path, executable=False)
check_regular(licenses_path, executable=False)

try:
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
except Exception as exc:
    fail(f"invalid manifest.json: {exc}")

if not isinstance(manifest, dict):
    fail("manifest.json must be a JSON object")
if manifest.get("schemaVersion") != 1:
    fail(f"unexpected manifest schemaVersion: {manifest.get('schemaVersion')}")
if manifest.get("transcriptionOnly") is not True:
    fail("manifest.json must declare transcriptionOnly: true")
if manifest.get("weightsBundled") is not False:
    fail("manifest.json must declare weightsBundled: false")

standalone_whisper_only = manifest.get("standaloneWhisperOnly") is True
check_regular(bundle / "whisper-cli", executable=True)
if not standalone_whisper_only:
    check_regular(bundle / "hewn", executable=True)

optional_names = ("hewn-whisper-helper", "sherpa-onnx-offline", "parakeet-cli", "parakeet-coreml-cli")
present_optionals = []
for opt in optional_names:
    opt_path = bundle / opt
    if opt_path.exists():
        check_regular(opt_path, executable=True)
        present_optionals.append(opt)

if not standalone_whisper_only:
    aq = manifest.get("afterquill") or {}
    if aq.get("commit") != exp_aq_commit or aq.get("tarballSha256") != exp_aq_sha:
        fail("manifest.json Afterquill commit or tarball SHA-256 does not match pinned values")

wh = manifest.get("whisperCpp") or {}
if wh.get("commit") != exp_wh_commit or wh.get("tarballSha256") != exp_wh_sha:
    fail("manifest.json whisper.cpp commit or tarball SHA-256 does not match pinned values")

if exp_arch and manifest.get("arch") != exp_arch:
    fail(f"manifest arch '{manifest.get('arch')}' does not match expected '{exp_arch}'")

binaries = manifest.get("binaries") or {}
if not isinstance(binaries, dict):
    fail("manifest.json binaries must be a JSON object")

required_bins = ["whisper-cli"] if standalone_whisper_only else ["hewn", "whisper-cli"]
for name in required_bins + [n for n in present_optionals if n != "hewn"]:
    entry = binaries.get(name)
    if not isinstance(entry, dict) or not entry.get("sha256"):
        fail(f"manifest.json missing sha256 for '{name}'")
    actual = sha256_of(bundle / name)
    if actual != entry["sha256"]:
        fail(f"SHA-256 mismatch for {name}: expected {entry['sha256']}, got {actual}")

# Reject missing binaries that manifest claims are bundled.
for declared in list(binaries.keys()):
    p = bundle / declared
    if not p.exists():
        fail(f"manifest.json declares '{declared}' but file is missing")
PY

bins=()
for candidate in hewn whisper-cli hewn-whisper-helper sherpa-onnx-offline parakeet-cli parakeet-coreml-cli; do
  if [[ -f "$BUNDLE_DIR/$candidate" ]]; then
    bins+=("$BUNDLE_DIR/$candidate")
  fi
done

os_name="$(uname -s)"
if (( ! SKIP_RELOCATION )); then
  if [[ "$os_name" == "Darwin" ]]; then
    for bin in "${bins[@]}"; do
      if [[ -n "$EXPECTED_ARCH" ]]; then
        archs="$(lipo -archs "$bin")"
        [[ "$archs" == "$EXPECTED_ARCH" ]] || fail "$bin arch '$archs' != expected '$EXPECTED_ARCH'"
      fi
      bad="$(otool -L "$bin" | awk 'NR>1 {print $1}' | grep -vE '^(/System/|/usr/lib/)' || true)"
      [[ -z "$bad" ]] || fail "non-system dependency in $bin: $bad"
      rpaths="$(otool -l "$bin" | awk '/LC_RPATH/{f=1; next} f && /path /{print $2; f=0}')"
      [[ -z "$rpaths" ]] || fail "unexpected LC_RPATH in $bin: $rpaths"
      minos="$(otool -l "$bin" | awk '/LC_BUILD_VERSION/{f=1} f && /minos/{print $2; exit}')"
      if [[ -n "$minos" ]]; then
        major="${minos%%.*}"
        [[ "$major" -le 26 ]] || fail "$bin minos $minos exceeds macOS 26.0"
      fi
    done
  elif [[ "$os_name" == "Linux" ]]; then
    for bin in "${bins[@]}"; do
      out="$(ldd "$bin" 2>&1 || true)"
      if printf '%s\n' "$out" | grep -q 'not found'; then
        fail "unresolved shared library in $bin: $out"
      fi
      bad="$(printf '%s\n' "$out" | awk '/=>/ {print $3}' | grep -vE '^(/lib|/usr/lib|$)' || true)"
      [[ -z "$bad" ]] || fail "non-system shared library in $bin: $bad"
    done
  fi
fi

if [[ "$os_name" == "Darwin" && "$SKIP_CODESIGN" -eq 0 ]]; then
  for bin in "${bins[@]}"; do
    codesign --verify --strict "$bin" >/dev/null || fail "code signature verification failed for $bin"
  done
fi

echo "PASS speech bundle verified: $BUNDLE_DIR"
