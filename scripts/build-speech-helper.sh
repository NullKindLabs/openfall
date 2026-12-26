#!/usr/bin/env bash
# Build and stage a reproducible, pinned, transcription-only Afterquill + Parakeet speech bundle for Windwake.
#
# Bundles:
#   - hewn                  (pinned NullKindLabs/afterquill hewn-cli)
#   - whisper-cli           (pinned ggml-org/whisper.cpp, static ggml, no OpenMP/Homebrew dylibs)
#   - hewn-whisper-helper   (same pinned whisper.cpp source + Afterquill helper fixes)
#   - parakeet-cli          (pinned mudler/parakeet.cpp + pinned ggml, static, Metal embedded on macOS)
#   - LICENSES.txt          (third-party attribution + whisper.cpp, parakeet.cpp, and ggml MIT LICENSE texts)
#   - manifest.json         (pinned SHAs, tarball checksums, binary checksums, build metadata)
#
# Does NOT build or bundle llama-completion, parakeet-server, or any model weights.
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

readonly PARAKEET_REPO="mudler/parakeet.cpp"
readonly PARAKEET_TAG="v0.6.1"
readonly PARAKEET_VERSION="0.6.1"
readonly PARAKEET_COMMIT="5c9b0fbbd8e611d88e47d7e1ebae9bca9b447e8f"
readonly PARAKEET_TAR_SHA="a6544898a6721a9ab54a8af37362cb9a79a8b50feaf16a597091790a8874debe"

readonly PARAKEET_GGML_REPO="ggml-org/ggml"
readonly PARAKEET_GGML_COMMIT="e705c5fed490514458bdd2eaddc43bd098fcce9b"
readonly PARAKEET_GGML_TAR_SHA="77eacb7cc20c2e47ffbaa5a69fe6f9fd9da0bea2a6431b7fae1a8283cb2c4e43"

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
  exec "$ROOT/scripts/verify-speech-bundle.sh" "$OUT_DIR" --require-parakeet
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
require_cmd git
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

PK_GGUF_SOURCE_BUILD=0
if [[ -z "$PARAKEET_GGUF_BIN" ]]; then
  PK_GGUF_SOURCE_BUILD=1
  fetch_and_verify "parakeet.cpp $PARAKEET_TAG" "$PARAKEET_REPO" "$PARAKEET_COMMIT" "$PARAKEET_TAR_SHA" "parakeet"
  fetch_and_verify "ggml $PARAKEET_GGML_COMMIT" "$PARAKEET_GGML_REPO" "$PARAKEET_GGML_COMMIT" "$PARAKEET_GGML_TAR_SHA" "parakeet-ggml"
fi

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

# 3. Build pinned standalone parakeet-cli (MIT, static, transcription-only; no parakeet-server/CED/voice-detect).
PARAKEET_BUILT_BIN=""
if (( PK_GGUF_SOURCE_BUILD )); then
  PK_GGML_DEST="$SRC/parakeet/third_party/ggml"
  PK_GGML_STAMP="$PK_GGML_DEST/.windwake-ggml-sha"
  if [[ ! -f "$PK_GGML_STAMP" || "$(cat "$PK_GGML_STAMP")" != "$PARAKEET_GGML_TAR_SHA" ]]; then
    rm -rf "$PK_GGML_DEST"
    mkdir -p "$PK_GGML_DEST"
    cp -R "$SRC/parakeet-ggml/." "$PK_GGML_DEST/"
    git -C "$PK_GGML_DEST" init -q
    printf '%s\n' "$PARAKEET_GGML_TAR_SHA" > "$PK_GGML_STAMP"
  fi
  echo "== Applying pinned parakeet.cpp ggml patches"
  bash "$SRC/parakeet/scripts/apply_ggml_patches.sh" > "$BUILD_ROOT/parakeet-patch.log" 2>&1

  PARAKEET_BUILD="$BUILD_ROOT/build-parakeet"
  rm -rf "$PARAKEET_BUILD"
  pk_cmake_args=(
    -S "$SRC/parakeet"
    -B "$PARAKEET_BUILD"
    -DCMAKE_BUILD_TYPE=Release
    -DBUILD_SHARED_LIBS=OFF
    -DPARAKEET_SHARED=OFF
    -DGGML_NATIVE=OFF
    -DGGML_BACKEND_DL=OFF
    -DGGML_OPENMP=OFF
    -DPARAKEET_BUILD_CLI=ON
    -DPARAKEET_BUILD_SERVER=OFF
    -DPARAKEET_BUILD_TESTS=OFF
    -DPARAKEET_WITH_CED=OFF
    -DPARAKEET_WITH_VOICEDETECT=OFF
    -DPARAKEET_VERSION="$PARAKEET_VERSION"
  )
  if [[ "$PLATFORM" == "macos" ]]; then
    pk_cmake_args+=(
      -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOS_MIN"
      -DCMAKE_OSX_ARCHITECTURES=arm64
      -DPARAKEET_GGML_METAL=ON
      -DGGML_METAL_EMBED_LIBRARY=ON
      -DGGML_ACCELERATE=ON
    )
  else
    pk_cmake_args+=(
      -DPARAKEET_GGML_METAL=OFF
      -DGGML_ACCELERATE=OFF
    )
  fi
  echo "== Configuring parakeet.cpp $PARAKEET_TAG ($PLATFORM, $ARCH, static, CLI-only)"
  cmake "${pk_cmake_args[@]}" > "$BUILD_ROOT/parakeet-config.log" 2>&1
  echo "== Building parakeet-cli (-j $JOBS)"
  cmake --build "$PARAKEET_BUILD" --target parakeet-cli -j "$JOBS" > "$BUILD_ROOT/parakeet-build.log" 2>&1
  PARAKEET_BUILT_BIN="$PARAKEET_BUILD/examples/cli/parakeet-cli"
  if [[ ! -x "$PARAKEET_BUILT_BIN" ]]; then
    echo "error: expected built parakeet-cli at $PARAKEET_BUILT_BIN" >&2
    exit 1
  fi
  if [[ -e "$PARAKEET_BUILD/examples/server/parakeet-server" ]]; then
    echo "error: unexpected parakeet-server artifact built at $PARAKEET_BUILD/examples/server/parakeet-server" >&2
    exit 1
  fi
fi

OUT_DIR="${OUT_DIR%/}"
# 4. Stage atomically with strict modes and zero model weights / llama / HTTP server workers.
mkdir -p "$(dirname "$OUT_DIR")"
STAGE="$(mktemp -d "$(dirname "$OUT_DIR")/.speech-bundle.stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

cp "$HEWN_BIN" "$STAGE/hewn"
cp "$WHISPER_BUILD/bin/whisper-cli" "$STAGE/whisper-cli"
cp "$WHISPER_BUILD/bin/hewn-whisper-helper" "$STAGE/hewn-whisper-helper"
chmod 0755 "$STAGE/hewn" "$STAGE/whisper-cli" "$STAGE/hewn-whisper-helper"

if (( PK_GGUF_SOURCE_BUILD )); then
  cp "$PARAKEET_BUILT_BIN" "$STAGE/parakeet-cli"
  chmod 0755 "$STAGE/parakeet-cli"
fi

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
  echo "3. parakeet.cpp (parakeet-cli, GGUF Parakeet runtime) — $PARAKEET_TAG ($PARAKEET_COMMIT)"
  echo "   Source: https://github.com/$PARAKEET_REPO/tree/$PARAKEET_COMMIT"
  echo "   Tarball SHA-256: $PARAKEET_TAR_SHA"
  echo "   Bundled ggml commit: $PARAKEET_GGML_COMMIT (https://github.com/$PARAKEET_GGML_REPO/tree/$PARAKEET_GGML_COMMIT, tarball SHA-256: $PARAKEET_GGML_TAR_SHA)"
  echo "   Bundled single-header WAV reader: dr_wav.h (MIT-0 / Public Domain)"
  if (( PK_GGUF_SOURCE_BUILD )); then
    echo "   License: MIT (parakeet.cpp and ggml reproduced below; parakeet-server excluded)"
  else
    echo "   Override binary staged via --parakeet-gguf-bin (see license below if provided)"
  fi
  echo
  echo "4. Speech model weights are NOT bundled. Users explicitly download curated MIT Whisper weights or point to local files."
  echo "   - whisper-small-q5_1 (default): sha256=ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb (190,085,487 bytes)"
  echo "   - whisper-large-v3-q5_0 (optional): sha256=d75795ecff3f83b5faa89d1900604ad8c780abd5739fae406de19f23ecd98ad1 (1,081,140,203 bytes)"
  echo "   - Parakeet GGUF (.gguf) weights are user-supplied and retain upstream licenses (e.g. CC-BY-4.0 for NVIDIA Parakeet TDT v2/v3; NVIDIA Open Model License for EOU 120M)."
  echo
  if [[ -f "$SRC/whisper/LICENSE" ]]; then
    echo "--- whisper.cpp LICENSE ---"
    cat "$SRC/whisper/LICENSE"
  fi
  if (( PK_GGUF_SOURCE_BUILD )); then
    if [[ -f "$SRC/parakeet/LICENSE" ]]; then
      echo
      echo "--- parakeet.cpp LICENSE ---"
      cat "$SRC/parakeet/LICENSE"
    fi
    if [[ -f "$SRC/parakeet/third_party/ggml/LICENSE" ]]; then
      echo
      echo "--- ggml (for parakeet.cpp) LICENSE ---"
      cat "$SRC/parakeet/third_party/ggml/LICENSE"
    fi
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
  "$PARAKEET_REPO" "$PARAKEET_TAG" "$PARAKEET_VERSION" "$PARAKEET_COMMIT" "$PARAKEET_TAR_SHA" \
  "$PARAKEET_GGML_REPO" "$PARAKEET_GGML_COMMIT" "$PARAKEET_GGML_TAR_SHA" \
  "$PK_GGUF_SOURCE_BUILD" \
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
    pk_repo, pk_tag, pk_version, pk_commit, pk_sha,
    pk_ggml_repo, pk_ggml_commit, pk_ggml_sha,
    pk_gguf_source_build,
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
if pk_gguf_sha:
    if pk_gguf_source_build == "1":
        manifest["parakeetCpp"] = {
            "repo": pk_repo,
            "tag": pk_tag,
            "version": pk_version,
            "commit": pk_commit,
            "tarballSha256": pk_sha,
            "ggmlRepo": pk_ggml_repo,
            "ggmlCommit": pk_ggml_commit,
            "ggmlTarballSha256": pk_ggml_sha,
            "license": "MIT",
            "sourceBuild": True,
            "staticBuild": True,
            "serverBuilt": False,
            "ggmlNative": False,
            "ggmlOpenMP": False,
            "ggmlBackendDL": False,
            "ggmlMetal": platform == "macos",
        }
    else:
        manifest["parakeetCpp"] = {
            "sourceBuild": False,
            "prebuiltOverride": True,
            "serverBuilt": False,
        }
Path(out_path).write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
PY
chmod 0644 "$STAGE/manifest.json"

"$ROOT/scripts/verify-speech-bundle.sh" "$STAGE" --expected-arch "$EXPECTED_ARCH" --require-parakeet

rm -rf "$OUT_DIR"
mv "$STAGE" "$OUT_DIR"
trap - EXIT

echo "Staged verified Windwake speech bundle at $OUT_DIR"
ls -lh "$OUT_DIR"
