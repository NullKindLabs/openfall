#!/usr/bin/env bash
# Verify a staged Windwake local speech bundle directory (`Contents/Resources/speech`).
#
# Checks:
#   - Required files exist as regular non-symlink files: whisper-cli, LICENSES.txt, manifest.json (and hewn unless standaloneWhisperOnly: true)
#   - Optional hewn-whisper-helper, sherpa-onnx-offline, parakeet-cli, parakeet-coreml-cli, if present, pass identical checks
#   - Executables are non-empty, executable, and not group/other-writable
#   - No model weights, llama-completion / llama-cli / llama-server, or parakeet-server binaries are bundled
#   - manifest.json pins match expected Afterquill/whisper.cpp/parakeet.cpp/ggml commits, tarball SHAs, and binary SHA-256 checksums
#   - Optional --require-parakeet enforces at least one verified standalone Parakeet runtime
#   - On macOS: arm64 arch, only /System/ and /usr/lib/ linked, no LC_RPATH, minos <= 26.0, codesign
#   - On Linux: ldd resolves all deps from system library directories only
#
# Usage:
#   scripts/verify-speech-bundle.sh <bundle_dir> [--expected-arch arm64|x86_64]
#                                   [--require-parakeet] [--skip-codesign] [--skip-relocation]
set -euo pipefail

readonly EXPECTED_AFTERQUILL_COMMIT="239b15ed9c092bc8967129fcafaa9145851d11b5"
readonly EXPECTED_AFTERQUILL_TAR_SHA="24ea61d9fd631f47a38a9f1539e63140926df66173e375fc3c706eab1411c803"
readonly EXPECTED_WHISPER_COMMIT="96ec4d9823e9d0211944172da35f9f29134af990"
readonly EXPECTED_WHISPER_TAR_SHA="4d46e659151f31535b3947e322a58b0c604d3cbe93dfb284294e989a19d25ad7"
readonly EXPECTED_PARAKEET_COMMIT="5c9b0fbbd8e611d88e47d7e1ebae9bca9b447e8f"
readonly EXPECTED_PARAKEET_TAR_SHA="a6544898a6721a9ab54a8af37362cb9a79a8b50feaf16a597091790a8874debe"
readonly EXPECTED_PARAKEET_GGML_COMMIT="e705c5fed490514458bdd2eaddc43bd098fcce9b"
readonly EXPECTED_PARAKEET_GGML_TAR_SHA="77eacb7cc20c2e47ffbaa5a69fe6f9fd9da0bea2a6431b7fae1a8283cb2c4e43"

if [[ $# -lt 1 ]]; then
  echo "usage: $0 <bundle_dir> [--expected-arch ARCH] [--require-parakeet] [--skip-codesign] [--skip-relocation]" >&2
  exit 2
fi

BUNDLE_DIR="$1"
shift

EXPECTED_ARCH=""
REQUIRE_PARAKEET=0
SKIP_CODESIGN=0
SKIP_RELOCATION=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --expected-arch) EXPECTED_ARCH="$2"; shift 2 ;;
    --require-parakeet) REQUIRE_PARAKEET=1; shift ;;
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
    llama-completion|llama-cli|llama-server|parakeet-server)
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
  "$EXPECTED_PARAKEET_COMMIT" "$EXPECTED_PARAKEET_TAR_SHA" \
  "$EXPECTED_PARAKEET_GGML_COMMIT" "$EXPECTED_PARAKEET_GGML_TAR_SHA" \
  "$EXPECTED_ARCH" "$REQUIRE_PARAKEET" <<'PY'
import hashlib
import json
import os
import stat
import sys
from pathlib import Path

bundle = Path(sys.argv[1])
(
    exp_aq_commit, exp_aq_sha,
    exp_wh_commit, exp_wh_sha,
    exp_pk_commit, exp_pk_sha,
    exp_pk_ggml_commit, exp_pk_ggml_sha,
    exp_arch, require_parakeet_raw,
) = sys.argv[2:]
require_parakeet = require_parakeet_raw == "1"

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

parakeet_bins = [n for n in ("sherpa-onnx-offline", "parakeet-cli", "parakeet-coreml-cli") if n in present_optionals]
if require_parakeet and not parakeet_bins:
    fail("bundle must include at least one verified standalone Parakeet runtime (parakeet-cli, sherpa-onnx-offline, or parakeet-coreml-cli)")

runtimes = manifest.get("runtimes")
if runtimes is not None:
    if not isinstance(runtimes, dict):
        fail("manifest.json runtimes must be a JSON object")
    expected_flags = {
        "whisperCli": (bundle / "whisper-cli").exists(),
        "hewnHelper": (bundle / "hewn").exists(),
        "parakeetONNX": "sherpa-onnx-offline" in present_optionals,
        "parakeetGGUF": "parakeet-cli" in present_optionals,
        "parakeetCoreML": "parakeet-coreml-cli" in present_optionals,
    }
    for key, actual_flag in expected_flags.items():
        if key in runtimes and bool(runtimes[key]) != actual_flag:
            fail(f"manifest.json runtimes.{key} ({runtimes[key]!r}) does not match bundled binaries ({actual_flag!r})")

if "parakeet-cli" in present_optionals:
    pk = manifest.get("parakeetCpp")
    if not isinstance(pk, dict):
        fail("manifest.json must include parakeetCpp metadata when parakeet-cli is bundled")
    if pk.get("serverBuilt") is True:
        fail("manifest.json must declare parakeetCpp.serverBuilt: false")
    if pk.get("prebuiltOverride") is not True:
        if pk.get("sourceBuild") is not True:
            fail("manifest.json parakeetCpp must declare sourceBuild: true (or explicit prebuiltOverride: true)")
        if pk.get("commit") != exp_pk_commit or pk.get("tarballSha256") != exp_pk_sha:
            fail("manifest.json parakeetCpp commit or tarball SHA-256 does not match pinned values")
        if pk.get("ggmlCommit") != exp_pk_ggml_commit or pk.get("ggmlTarballSha256") != exp_pk_ggml_sha:
            fail("manifest.json parakeetCpp ggml commit or tarball SHA-256 does not match pinned values")
        licenses_text = licenses_path.read_text(encoding="utf-8", errors="replace")
        if "parakeet.cpp" not in licenses_text or "MIT" not in licenses_text:
            fail("LICENSES.txt must attribute parakeet.cpp and MIT license when parakeet-cli is built from source")
        if exp_pk_ggml_commit not in licenses_text:
            fail("LICENSES.txt must record the pinned ggml commit used by parakeet-cli")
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
