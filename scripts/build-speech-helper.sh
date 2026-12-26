#!/usr/bin/env bash
# Build and stage a reproducible, pinned, transcription-only Afterquill speech bundle for Windwake.
#
# Bundles:
#   - hewn                  (pinned NullKindLabs/afterquill hewn-cli)
#   - whisper-cli           (pinned ggml-org/whisper.cpp, static ggml, no OpenMP/Homebrew dylibs)
#   - hewn-whisper-helper   (same pinned whisper.cpp source + Afterquill helper fixes)
#   - LICENSES.txt          (third-party attribution + whisper.cpp MIT LICENSE text)
#   - manifest.json         (pinned SHAs, tarball checksums, binary checksums, build metadata)
#
# Does NOT build or bundle llama-completion or any model weights.
#
# Usage:
#   scripts/build-speech-helper.sh [--out DIR] [--build-dir DIR] [--sign IDENTITY]
#                                  [--platform auto|macos|linux] [--macos-min 26.0]
#                                  [--jobs N] [--verify-only]
#                                  [--parakeet-onnx-bin PATH] [--parakeet-gguf-bin PATH]
#                                  [--parakeet-coreml-bin PATH] [--parakeet-license-file PATH]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"

# Pinned upstream sources and verified SHA-256 tarball checksums.
readonly AFTERQUILL_REPO="NullKindLabs/afterquill"
readonly AFTERQUILL_TAG="v0.1.0-alpha.7"
readonly AFTERQUILL_COMMIT="239b15ed9c092bc8967129fcafaa9145851d11b5"
readonly AFTERQUILL_TAR_SHA="24ea61d9fd631f47a38a9f1539e63140926df66173e375fc3c706eab1411c803"

readonly WHISPER_REPO="ggml-org/whisper.cpp"
readonly WHISPER_TAG="v1.9.6"
readonly WHISPER_COMMIT="96ec4d9823e9d0211944172da35f9f29134af990"
readonly WHISPER_TAR_SHA="4d46e659151f31535b3947e322a58b0c604d3cbe93dfb284294e989a19d25ad7"

OUT_DIR="${SPEECH_OUT_DIR:-$ROOT/.build/speech-bundle}"
BUILD_ROOT="${SPEECH_BUILD_DIR:-$ROOT/.build/speech-build}"
SIGN_IDENTITY="${SPEECH_SIGN_IDENTITY:--}"
PLATFORM="auto"
MACOS_MIN="26.0"
JOBS=""
VERIFY_ONLY=0
PARAKEET_ONNX_BIN=""
PARAKEET_GGUF_BIN=""
PARAKEET_COREML_BIN=""
PARAKEET_LICENSE_FILE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) OUT_DIR="$2"; shift 2 ;;
    --build-dir) BUILD_ROOT="$2"; shift 2 ;;
    --sign) SIGN_IDENTITY="$2"; shift 2 ;;
    --platform) PLATFORM="$2"; shift 2 ;;
    --macos-min) MACOS_MIN="$2"; shift 2 ;;
    --jobs) JOBS="$2"; shift 2 ;;
    --parakeet-onnx-bin) PARAKEET_ONNX_BIN="$2"; shift 2 ;;
    --parakeet-gguf-bin) PARAKEET_GGUF_BIN="$2"; shift 2 ;;
    --parakeet-coreml-bin) PARAKEET_COREML_BIN="$2"; shift 2 ;;
    --parakeet-license-file) PARAKEET_LICENSE_FILE="$2"; shift 2 ;;
    --verify-only) VERIFY_ONLY=1; shift ;;
    -h|--help)
      sed -n '2,20p' "$0"
      exit 0
      ;;
    *)
      echo "error: unknown option '$1'" >&2
      exit 2
      ;;
  esac
done

if (( VERIFY_ONLY )); then
  exec "$ROOT/scripts/verify-speech-bundle.sh" "$OUT_DIR"
fi

if [[ "$PLATFORM" == "auto" ]]; then
  case "$(uname -s)" in
    Darwin) PLATFORM="macos" ;;
    Linux) PLATFORM="linux" ;;
    *) echo "error: unsupported OS '$(uname -s)'" >&2; exit 1 ;;
  esac
fi

if [[ "$PLATFORM" != "macos" && "$PLATFORM" != "linux" ]]; then
  echo "error: --platform must be macos, linux, or auto (got '$PLATFORM')" >&2
  exit 2
fi

if [[ -z "$JOBS" ]]; then
  if [[ "$PLATFORM" == "macos" ]]; then
    JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
  else
    JOBS="$(nproc 2>/dev/null || echo 4)"
  fi
fi

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "error: required tool '$1' is missing" >&2
    exit 1
  fi
}

require_cmd curl
require_cmd tar
require_cmd cmake
require_cmd cargo
require_cmd python3
if [[ "$PLATFORM" == "macos" ]]; then
  require_cmd codesign
  require_cmd otool
  require_cmd lipo
else
  require_cmd ldd
fi

SRC="$BUILD_ROOT/src"
mkdir -p "$SRC" "$BUILD_ROOT"

fetch_and_verify() {
  local label="$1" repo="$2" commit="$3" expected_sha="$4" dest_name="$5"
  local tar="$SRC/$dest_name.tar.gz"
  local dir="$SRC/$dest_name"
  local stamp="$SRC/$dest_name.verified"

  if [[ -d "$dir" && -f "$stamp" && "$(cat "$stamp")" == "$expected_sha" ]]; then
    echo "Using verified cached source: $dir"
    return
  fi
  if [[ ! -f "$tar" ]] || [[ "$(sha256_file "$tar")" != "$expected_sha" ]]; then
    rm -f "$tar"
    curl -fsSL --retry 2 -o "$tar" "https://github.com/${repo}/archive/${commit}.tar.gz"
  fi
  local actual
  actual="$(sha256_file "$tar")"
  if [[ "$actual" != "$expected_sha" ]]; then
    echo "error: SHA-256 mismatch for $label: expected $expected_sha, got $actual" >&2
    exit 1
  fi
  rm -rf "$dir"
  mkdir -p "$dir"
  tar -xzf "$tar" -C "$dir" --strip-components=1
  printf '%s\n' "$expected_sha" > "$stamp"
  echo "Verified $label ($commit, sha256=$actual)"
}

fetch_and_verify "Afterquill $AFTERQUILL_TAG" "$AFTERQUILL_REPO" "$AFTERQUILL_COMMIT" "$AFTERQUILL_TAR_SHA" "afterquill"
fetch_and_verify "whisper.cpp $WHISPER_TAG" "$WHISPER_REPO" "$WHISPER_COMMIT" "$WHISPER_TAR_SHA" "whisper"

# 1. Build static transcription-only whisper-cli + hewn-whisper-helper.
rm -rf "$SRC/whisper/examples/hewn-whisper-helper"
cp -R "$SRC/afterquill/scripts/worker-helper" "$SRC/whisper/examples/hewn-whisper-helper"
if ! grep -q "add_subdirectory(hewn-whisper-helper)" "$SRC/whisper/examples/CMakeLists.txt"; then
  printf '\n# Afterquill warm speech helper\nadd_subdirectory(hewn-whisper-helper)\n' >> "$SRC/whisper/examples/CMakeLists.txt"
fi

WHISPER_BUILD="$BUILD_ROOT/build-whisper"
rm -rf "$WHISPER_BUILD"

cmake_args=(
  -S "$SRC/whisper"
  -B "$WHISPER_BUILD"
  -DCMAKE_BUILD_TYPE=Release
  -DBUILD_SHARED_LIBS=OFF
  -DGGML_NATIVE=OFF
  -DGGML_BACKEND_DL=OFF
  -DGGML_OPENMP=OFF
  -DWHISPER_BUILD_TESTS=OFF
  -DWHISPER_BUILD_SERVER=OFF
  -DWHISPER_BUILD_EXAMPLES=ON
)

if [[ "$PLATFORM" == "macos" ]]; then
  ARCH="$(uname -m)"
  if [[ "$ARCH" != "arm64" ]]; then
    echo "error: macOS Windwake builds require Apple silicon (arm64), got '$ARCH'" >&2
    exit 1
  fi
  cmake_args+=(
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOS_MIN"
    -DGGML_METAL=ON
    -DGGML_METAL_EMBED_LIBRARY=ON
    -DGGML_ACCELERATE=ON
  )
else
  ARCH="$(uname -m)"
  cmake_args+=(
    -DGGML_METAL=OFF
    -DGGML_ACCELERATE=OFF
  )
fi

echo "== Configuring whisper.cpp ($PLATFORM, $ARCH, static, transcription-only)"
cmake "${cmake_args[@]}" > "$BUILD_ROOT/whisper-config.log" 2>&1
echo "== Building whisper-cli and hewn-whisper-helper (-j $JOBS)"
cmake --build "$WHISPER_BUILD" --target whisper-cli hewn-whisper-helper -j "$JOBS" > "$BUILD_ROOT/whisper-build.log" 2>&1

# 2. Build pinned Afterquill hewn-cli (reuses Afterquill's verified catalog & runtime).
echo "== Building hewn-cli (release, locked)"
cargo_args=(build --release --locked -p hewn-cli --manifest-path "$SRC/afterquill/Cargo.toml")
export CARGO_TARGET_DIR="$BUILD_ROOT/cargo-target"
if [[ "$PLATFORM" == "macos" ]]; then
  export MACOSX_DEPLOYMENT_TARGET="$MACOS_MIN"
  cargo_args+=(--target aarch64-apple-darwin)
  HEWN_BIN="$CARGO_TARGET_DIR/aarch64-apple-darwin/release/hewn"
else
  HEWN_BIN="$CARGO_TARGET_DIR/release/hewn"
fi
cargo "${cargo_args[@]}" > "$BUILD_ROOT/hewn-build.log" 2>&1

OUT_DIR="${OUT_DIR%/}"
# 3. Stage atomically with strict modes and zero model weights / llama worker.
mkdir -p "$(dirname "$OUT_DIR")"
STAGE="$(mktemp -d "$(dirname "$OUT_DIR")/.speech-bundle.stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

cp "$HEWN_BIN" "$STAGE/hewn"
cp "$WHISPER_BUILD/bin/whisper-cli" "$STAGE/whisper-cli"
cp "$WHISPER_BUILD/bin/hewn-whisper-helper" "$STAGE/hewn-whisper-helper"
chmod 0755 "$STAGE/hewn" "$STAGE/whisper-cli" "$STAGE/hewn-whisper-helper"

stage_optional_bin() {
  local src="$1" name="$2"
  [[ -n "$src" ]] || return 0
  if [[ ! -f "$src" || -L "$src" || ! -s "$src" || ! -x "$src" ]]; then
    echo "error: optional Parakeet runtime '$name' must be a regular, non-symlink, non-empty executable: $src" >&2
    exit 1
  fi
  cp "$src" "$STAGE/$name"
  chmod 0755 "$STAGE/$name"
}

stage_optional_bin "$PARAKEET_ONNX_BIN" "sherpa-onnx-offline"
stage_optional_bin "$PARAKEET_GGUF_BIN" "parakeet-cli"
stage_optional_bin "$PARAKEET_COREML_BIN" "parakeet-coreml-cli"

if [[ "$PLATFORM" == "macos" ]]; then
  echo "== Signing speech binaries with identity '$SIGN_IDENTITY'"
  for bin_name in whisper-cli hewn-whisper-helper hewn sherpa-onnx-offline parakeet-cli parakeet-coreml-cli; do
    if [[ -f "$STAGE/$bin_name" ]]; then
      codesign --force --sign "$SIGN_IDENTITY" "$STAGE/$bin_name"
    fi
  done
fi

{
  echo "Windwake bundled local speech runtime (transcription-only; no llama.cpp, no model weights)."
  echo
  echo "1. Afterquill CLI (hewn) — $AFTERQUILL_TAG ($AFTERQUILL_COMMIT)"
  echo "   Source: https://github.com/$AFTERQUILL_REPO/tree/$AFTERQUILL_COMMIT"
  echo "   Tarball SHA-256: $AFTERQUILL_TAR_SHA"
  echo "   Declared license: MIT (Cargo.toml / THIRD_PARTY_NOTICES.md; note: upstream repo root lacks a standalone LICENSE file at this commit)."
  echo
  echo "2. whisper.cpp (whisper-cli + hewn-whisper-helper) — $WHISPER_TAG ($WHISPER_COMMIT)"
  echo "   Source: https://github.com/$WHISPER_REPO/tree/$WHISPER_COMMIT"
  echo "   Tarball SHA-256: $WHISPER_TAR_SHA"
  echo "   License: MIT (reproduced below)"
  echo
  echo "3. Speech model weights are NOT bundled. Users explicitly download curated MIT weights or import local .bin files."
  echo "   - whisper-small-q5_1 (default): sha256=ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb (190,085,487 bytes)"
  echo "   - whisper-large-v3-q5_0 (optional): sha256=d75795ecff3f83b5faa89d1900604ad8c780abd5739fae406de19f23ecd98ad1 (1,081,140,203 bytes)"
  echo
  if [[ -f "$SRC/whisper/LICENSE" ]]; then
    echo "--- whisper.cpp LICENSE ---"
    cat "$SRC/whisper/LICENSE"
  fi
  if [[ -n "$PARAKEET_LICENSE_FILE" && -f "$PARAKEET_LICENSE_FILE" ]]; then
    echo
    echo "--- Standalone Parakeet runtime LICENSE ---"
    cat "$PARAKEET_LICENSE_FILE"
  fi
} > "$STAGE/LICENSES.txt"
chmod 0644 "$STAGE/LICENSES.txt"

HEWN_SHA="$(sha256_file "$STAGE/hewn")"
WHISPER_SHA="$(sha256_file "$STAGE/whisper-cli")"
HELPER_SHA="$(sha256_file "$STAGE/hewn-whisper-helper")"
PK_ONNX_SHA=""
PK_GGUF_SHA=""
PK_COREML_SHA=""
[[ -f "$STAGE/sherpa-onnx-offline" ]] && PK_ONNX_SHA="$(sha256_file "$STAGE/sherpa-onnx-offline")"
[[ -f "$STAGE/parakeet-cli" ]] && PK_GGUF_SHA="$(sha256_file "$STAGE/parakeet-cli")"
[[ -f "$STAGE/parakeet-coreml-cli" ]] && PK_COREML_SHA="$(sha256_file "$STAGE/parakeet-coreml-cli")"
EXPECTED_ARCH="$ARCH"
if [[ "$EXPECTED_ARCH" == "aarch64" ]]; then EXPECTED_ARCH="arm64"; fi

python3 - "$STAGE/manifest.json" \
  "$AFTERQUILL_REPO" "$AFTERQUILL_TAG" "$AFTERQUILL_COMMIT" "$AFTERQUILL_TAR_SHA" \
  "$WHISPER_REPO" "$WHISPER_TAG" "$WHISPER_COMMIT" "$WHISPER_TAR_SHA" \
  "$PLATFORM" "$EXPECTED_ARCH" "$MACOS_MIN" \
  "$HEWN_SHA" "$WHISPER_SHA" "$HELPER_SHA" \
  "$PK_ONNX_SHA" "$PK_GGUF_SHA" "$PK_COREML_SHA" <<'PY'
import json
import sys
from pathlib import Path

(
    out_path,
    aq_repo, aq_tag, aq_commit, aq_sha,
    wh_repo, wh_tag, wh_commit, wh_sha,
    platform, arch, macos_min,
    hewn_sha, whisper_sha, helper_sha,
    pk_onnx_sha, pk_gguf_sha, pk_coreml_sha,
) = sys.argv[1:]

binaries = {
    "hewn": {"sha256": hewn_sha},
    "whisper-cli": {"sha256": whisper_sha},
    "hewn-whisper-helper": {"sha256": helper_sha},
}
if pk_onnx_sha:
    binaries["sherpa-onnx-offline"] = {"sha256": pk_onnx_sha}
if pk_gguf_sha:
    binaries["parakeet-cli"] = {"sha256": pk_gguf_sha}
if pk_coreml_sha:
    binaries["parakeet-coreml-cli"] = {"sha256": pk_coreml_sha}

manifest = {
    "schemaVersion": 1,
    "product": "Windwake",
    "transcriptionOnly": True,
    "weightsBundled": False,
    "platform": platform,
    "arch": arch,
    "macosMinVersion": macos_min if platform == "macos" else None,
    "runtimes": {
        "whisperCli": True,
        "hewnHelper": True,
        "parakeetONNX": bool(pk_onnx_sha),
        "parakeetGGUF": bool(pk_gguf_sha),
        "parakeetCoreML": bool(pk_coreml_sha),
    },
    "afterquill": {
        "repo": aq_repo,
        "tag": aq_tag,
        "commit": aq_commit,
        "tarballSha256": aq_sha,
        "declaredLicense": "MIT",
        "rootLicenseFilePresent": False,
    },
    "whisperCpp": {
        "repo": wh_repo,
        "tag": wh_tag,
        "commit": wh_commit,
        "tarballSha256": wh_sha,
        "license": "MIT",
        "staticBuild": True,
        "ggmlNative": False,
        "ggmlOpenMP": False,
        "ggmlBackendDL": False,
        "ggmlMetal": platform == "macos",
    },
    "binaries": binaries,
    "curatedSpeechModels": [
        {
            "id": "whisper-small-q5_1",
            "default": True,
            "downloadSizeBytes": 190085487,
            "requiredStorageBytes": 260000000,
            "sha256": "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb",
            "license": "MIT",
        },
        {
            "id": "whisper-large-v3-q5_0",
            "default": False,
            "downloadSizeBytes": 1081140203,
            "requiredStorageBytes": 1200000000,
            "sha256": "d75795ecff3f83b5faa89d1900604ad8c780abd5739fae406de19f23ecd98ad1",
            "license": "MIT",
        },
    ],
}
Path(out_path).write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
PY
chmod 0644 "$STAGE/manifest.json"

"$ROOT/scripts/verify-speech-bundle.sh" "$STAGE" --expected-arch "$EXPECTED_ARCH"

rm -rf "$OUT_DIR"
mv "$STAGE" "$OUT_DIR"
trap - EXIT

echo "Staged verified Windwake speech bundle at $OUT_DIR"
ls -lh "$OUT_DIR"
