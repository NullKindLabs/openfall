#!/usr/bin/env bash
# Clean-machine smoke test for a bundled Windwake speech runtime (`Contents/Resources/speech`).
# Runs every bundled binary with stripped environment (`env -i`), empty temporary HOME/data/cache
# directories, and OS network isolation (`sandbox-exec` on macOS, `bwrap` on Linux when available),
# proving independence from any installed Hex.app or Afterquill.app.
#
# Usage:
#   scripts/check-speech-bundle-smoke.sh --bundle DIR [--expected-arch ARCH]
#                                        [--require-parakeet] [--skip-codesign] [--skip-relocation]
#                                        [--whisper-fixture MODEL.BIN WAV]
#                                        [--onnx-fixture MODEL_DIR WAV]
#                                        [--gguf-fixture MODEL.GGUF WAV]
#   scripts/check-speech-bundle-smoke.sh --self-test
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
VERIFY="$ROOT/scripts/verify-speech-bundle.sh"

BUNDLE_DIR=""
EXPECTED_ARCH=""
REQUIRE_PARAKEET=0
SKIP_CODESIGN=0
SKIP_RELOCATION=0
SELF_TEST=0
WHISPER_MODEL=""
WHISPER_WAV=""
PK_ONNX_DIR=""
PK_ONNX_WAV=""
PK_GGUF_MODEL=""
PK_GGUF_WAV=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bundle) BUNDLE_DIR="$2"; shift 2 ;;
    --expected-arch) EXPECTED_ARCH="$2"; shift 2 ;;
    --require-parakeet) REQUIRE_PARAKEET=1; shift ;;
    --skip-codesign) SKIP_CODESIGN=1; shift ;;
    --skip-relocation) SKIP_RELOCATION=1; shift ;;
    --whisper-fixture) WHISPER_MODEL="$2"; WHISPER_WAV="$3"; shift 3 ;;
    --onnx-fixture) PK_ONNX_DIR="$2"; PK_ONNX_WAV="$3"; shift 3 ;;
    --gguf-fixture) PK_GGUF_MODEL="$2"; PK_GGUF_WAV="$3"; shift 3 ;;
    --self-test) SELF_TEST=1; shift ;;
    -h|--help)
      sed -n '2,13p' "$0"
      exit 0
      ;;
    *) echo "error: unknown option '$1'" >&2; exit 2 ;;
  esac
done

run_isolated() {
  local clean_home="$1" clean_tmp="$2" clean_data="$3" clean_cache="$4" bundle_abs="$5"
  shift 5
  local os_name
  os_name="$(uname -s)"
  if [[ "$os_name" == "Darwin" ]]; then
    env -i PATH="/usr/bin:/bin" LC_ALL="C" HOME="$clean_home" TMPDIR="$clean_tmp" \
      /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)' "$@"
  elif command -v bwrap >/dev/null 2>&1 && \
    bwrap --unshare-net --ro-bind /usr /usr --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --proc /proc --dev /dev /bin/true >/dev/null 2>&1; then
    local extra_ro=("--ro-bind" "$bundle_abs" "$bundle_abs")
    if [[ -n "$WHISPER_MODEL" && -e "$WHISPER_MODEL" ]]; then
      local md
      md="$(cd "$(dirname "$WHISPER_MODEL")" && pwd -P)"
      extra_ro+=("--ro-bind" "$md" "$md")
    fi
    if [[ -n "$WHISPER_WAV" && -e "$WHISPER_WAV" ]]; then
      local wd
      wd="$(cd "$(dirname "$WHISPER_WAV")" && pwd -P)"
      extra_ro+=("--ro-bind" "$wd" "$wd")
    fi
    if [[ -n "$PK_ONNX_DIR" && -d "$PK_ONNX_DIR" ]]; then
      local pd
      pd="$(cd "$PK_ONNX_DIR" && pwd -P)"
      extra_ro+=("--ro-bind" "$pd" "$pd")
    fi
    if [[ -n "$PK_ONNX_WAV" && -e "$PK_ONNX_WAV" ]]; then
      local pwd_dir
      pwd_dir="$(cd "$(dirname "$PK_ONNX_WAV")" && pwd -P)"
      extra_ro+=("--ro-bind" "$pwd_dir" "$pwd_dir")
    fi
    if [[ -n "$PK_GGUF_MODEL" && -e "$PK_GGUF_MODEL" ]]; then
      local gd
      gd="$(cd "$(dirname "$PK_GGUF_MODEL")" && pwd -P)"
      extra_ro+=("--ro-bind" "$gd" "$gd")
    fi
    if [[ -n "$PK_GGUF_WAV" && -e "$PK_GGUF_WAV" ]]; then
      local gwd
      gwd="$(cd "$(dirname "$PK_GGUF_WAV")" && pwd -P)"
      extra_ro+=("--ro-bind" "$gwd" "$gwd")
    fi
    env -i PATH="/usr/bin:/bin" LC_ALL="C" HOME="$clean_home" TMPDIR="$clean_tmp" \
      XDG_DATA_HOME="$clean_data" XDG_CACHE_HOME="$clean_cache" \
      bwrap --unshare-net --die-with-parent \
      --ro-bind /usr /usr \
      --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin \
      --proc /proc --dev /dev \
      "${extra_ro[@]}" \
      --bind "$clean_home" "$clean_home" \
      --bind "$clean_tmp" "$clean_tmp" \
      --bind "$clean_data" "$clean_data" \
      --bind "$clean_cache" "$clean_cache" \
      -- "$@"
  else
    env -i PATH="/usr/bin:/bin" LC_ALL="C" HOME="$clean_home" TMPDIR="$clean_tmp" \
      XDG_DATA_HOME="$clean_data" XDG_CACHE_HOME="$clean_cache" \
      "$@"
  fi
}

smoke_bundle() {
  local dir="$1"
  shift
  local verify_args=("$dir")
  if [[ -n "$EXPECTED_ARCH" ]]; then verify_args+=(--expected-arch "$EXPECTED_ARCH"); fi
  if (( REQUIRE_PARAKEET )); then verify_args+=(--require-parakeet); fi
  if (( SKIP_CODESIGN )); then verify_args+=(--skip-codesign); fi
  if (( SKIP_RELOCATION )); then verify_args+=(--skip-relocation); fi

  "$VERIFY" "${verify_args[@]}"

  local bundle_abs
  bundle_abs="$(cd "$dir" && pwd -P)"

  local tmp
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN
  local clean_home="$tmp/home" clean_tmp="$tmp/tmp" clean_data="$tmp/data" clean_cache="$tmp/cache"
  mkdir -p -m 0700 "$clean_home" "$clean_tmp" "$clean_data" "$clean_cache"

  # 1. whisper-cli responds cleanly with stripped env and zero pre-installed models.
  local whisper_out
  whisper_out="$(run_isolated "$clean_home" "$clean_tmp" "$clean_data" "$clean_cache" "$bundle_abs" \
    "$bundle_abs/whisper-cli" --help 2>&1 || true)"
  if [[ -z "$whisper_out" ]]; then
    echo "FAIL whisper-cli --help produced no output" >&2
    return 1
  fi
  echo "PASS clean-machine whisper-cli --help"

  # 2. If hewn is bundled, verify clean catalog listing with zero installed models and no external app.
  if [[ -f "$bundle_abs/hewn" ]]; then
    run_isolated "$clean_home" "$clean_tmp" "$clean_data" "$clean_cache" "$bundle_abs" \
      "$bundle_abs/hewn" --help >/dev/null
    echo "PASS clean-machine hewn --help"

    local list_json
    list_json="$(run_isolated "$clean_home" "$clean_tmp" "$clean_data" "$clean_cache" "$bundle_abs" \
      "$bundle_abs/hewn" models list --data-dir "$clean_data/speech" --json)"
    python3 - "$list_json" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
installed = data.get("installed") or []
catalog_payload = (data.get("catalog") or {}).get("catalog") or (data.get("catalog") or {})
models = catalog_payload.get("models") or []
speech_models = [m for m in models if m.get("kind") == "speech"]
if not speech_models:
    raise SystemExit("FAIL hewn models list returned no curated speech models")
if installed:
    raise SystemExit(f"FAIL clean-machine data dir unexpectedly has installed models: {installed}")
print(f"PASS clean-machine hewn models list ({len(speech_models)} curated speech model(s), 0 installed)")
PY
  else
    echo "PASS standalone whisper-cli bundle verified without hewn"
  fi

  # 3. Verify any bundled standalone Parakeet runtime responds cleanly under isolation.
  local pk_checked=0
  for pk in sherpa-onnx-offline parakeet-cli parakeet-coreml-cli; do
    if [[ -f "$bundle_abs/$pk" ]]; then
      local pk_out
      pk_out="$(run_isolated "$clean_home" "$clean_tmp" "$clean_data" "$clean_cache" "$bundle_abs" \
        "$bundle_abs/$pk" --help 2>&1 || true)"
      if [[ -z "$pk_out" ]]; then
        echo "FAIL $pk --help produced no output" >&2
        return 1
      fi
      if [[ "$pk" == "parakeet-cli" ]]; then
        if ! printf '%s\n' "$pk_out" | grep -qi 'usage' || ! printf '%s\n' "$pk_out" | grep -qi 'transcribe'; then
          echo "FAIL parakeet-cli --help did not print expected usage/transcribe contract" >&2
          return 1
        fi
        local pk_ver
        pk_ver="$(run_isolated "$clean_home" "$clean_tmp" "$clean_data" "$clean_cache" "$bundle_abs" \
          "$bundle_abs/parakeet-cli" --version)"
        if [[ -z "$pk_ver" ]]; then
          echo "FAIL parakeet-cli --version produced no output" >&2
          return 1
        fi
        python3 - "$bundle_abs/manifest.json" "$pk_ver" <<'PY'
import json, sys
from pathlib import Path
m = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
pk_ver = sys.argv[2].strip()
meta = m.get("parakeetCpp") or {}
if meta.get("sourceBuild") is True and meta.get("version"):
    expected = f"parakeet-cli {meta['version']}"
    if pk_ver != expected:
        raise SystemExit(f"FAIL parakeet-cli --version mismatch: expected '{expected}', got '{pk_ver}'")
print(f"PASS clean-machine parakeet-cli --version ({pk_ver})")
PY
      fi
      echo "PASS clean-machine $pk --help"
      pk_checked=$((pk_checked + 1))
    fi
  done
  if (( REQUIRE_PARAKEET && pk_checked == 0 )); then
    echo "FAIL --require-parakeet set but no standalone Parakeet runtime was checked" >&2
    return 1
  fi

  # 4. Optional real fixture transcription checks.
  if [[ -n "$WHISPER_MODEL" && -n "$WHISPER_WAV" ]]; then
    local tx_out
    tx_out="$(run_isolated "$clean_home" "$clean_tmp" "$clean_data" "$clean_cache" "$bundle_abs" \
      "$bundle_abs/whisper-cli" -m "$WHISPER_MODEL" -f "$WHISPER_WAV" -l auto -nt 2>/dev/null)"
    if [[ -z "${tx_out// /}" ]]; then
      echo "FAIL whisper-cli fixture transcription produced empty output" >&2
      return 1
    fi
    echo "PASS whisper-cli fixture transcription succeeded"
  fi

  if [[ -n "$PK_ONNX_DIR" && -n "$PK_ONNX_WAV" ]]; then
    if [[ ! -f "$bundle_abs/sherpa-onnx-offline" ]]; then
      echo "FAIL --onnx-fixture supplied but sherpa-onnx-offline is not bundled" >&2
      return 1
    fi
    local enc dec joi tok
    enc="$(find "$PK_ONNX_DIR" -maxdepth 1 -name 'encoder*.onnx' | sort | head -n1)"
    dec="$(find "$PK_ONNX_DIR" -maxdepth 1 -name 'decoder*.onnx' | sort | head -n1)"
    joi="$(find "$PK_ONNX_DIR" -maxdepth 1 -name 'joiner*.onnx' | sort | head -n1)"
    tok="$PK_ONNX_DIR/tokens.txt"
    local pk_tx
    pk_tx="$(run_isolated "$clean_home" "$clean_tmp" "$clean_data" "$clean_cache" "$bundle_abs" \
      "$bundle_abs/sherpa-onnx-offline" --model-type=nemo_transducer \
      --encoder="$enc" --decoder="$dec" --joiner="$joi" --tokens="$tok" \
      "$PK_ONNX_WAV" 2>/dev/null)"
    if [[ -z "${pk_tx// /}" ]]; then
      echo "FAIL sherpa-onnx-offline fixture transcription produced empty output" >&2
      return 1
    fi
    echo "PASS sherpa-onnx-offline fixture transcription succeeded"
  fi

  if [[ -n "$PK_GGUF_MODEL" && -n "$PK_GGUF_WAV" ]]; then
    if [[ ! -f "$bundle_abs/parakeet-cli" ]]; then
      echo "FAIL --gguf-fixture supplied but parakeet-cli is not bundled" >&2
      return 1
    fi
    local gguf_tx
    gguf_tx="$(run_isolated "$clean_home" "$clean_tmp" "$clean_data" "$clean_cache" "$bundle_abs" \
      "$bundle_abs/parakeet-cli" transcribe \
      --model "$PK_GGUF_MODEL" \
      --input "$PK_GGUF_WAV" \
      --threads 2 \
      --json)"
    python3 - "$gguf_tx" <<'PY'
import json, sys
payload = json.loads(sys.argv[1])
text = payload.get("text")
if not isinstance(text, str) or not text.strip():
    raise SystemExit("FAIL parakeet-cli fixture JSON output is missing non-empty text")
print("PASS parakeet-cli fixture transcription succeeded")
PY
  fi

  echo "PASS clean-machine speech bundle smoke test: $dir"
}

run_self_test() {
  python3 - "$ROOT" <<'PY'
import hashlib, json, os, shutil, subprocess, sys, tempfile
from pathlib import Path

root = Path(sys.argv[1])
smoke = root / "scripts/check-speech-bundle-smoke.sh"
AQ_COMMIT = "239b15ed9c092bc8967129fcafaa9145851d11b5"
AQ_SHA = "24ea61d9fd631f47a38a9f1539e63140926df66173e375fc3c706eab1411c803"
WH_COMMIT = "96ec4d9823e9d0211944172da35f9f29134af990"
WH_SHA = "4d46e659151f31535b3947e322a58b0c604d3cbe93dfb284294e989a19d25ad7"
PK_COMMIT = "5c9b0fbbd8e611d88e47d7e1ebae9bca9b447e8f"
PK_SHA = "a6544898a6721a9ab54a8af37362cb9a79a8b50feaf16a597091790a8874debe"
PK_GGML_COMMIT = "e705c5fed490514458bdd2eaddc43bd098fcce9b"
PK_GGML_SHA = "77eacb7cc20c2e47ffbaa5a69fe6f9fd9da0bea2a6431b7fae1a8283cb2c4e43"

def sha(p: Path) -> str:
    return hashlib.sha256(p.read_bytes()).hexdigest()

def make_exec(p: Path, body: str) -> None:
    p.write_text(body, encoding="utf-8")
    os.chmod(p, 0o755)

def write_manifest(bundle: Path, bins: list[str], standalone_whisper_only: bool = False) -> None:
    (bundle / "LICENSES.txt").write_text(
        f"MIT\nApache-2.0\nparakeet.cpp\nggml {PK_GGML_COMMIT}\n",
        encoding="utf-8",
    )
    os.chmod(bundle / "LICENSES.txt", 0o644)
    m = {
        "schemaVersion": 1,
        "product": "Windwake",
        "transcriptionOnly": True,
        "weightsBundled": False,
        "standaloneWhisperOnly": standalone_whisper_only,
        "platform": "linux",
        "arch": "x86_64",
        "runtimes": {
            "whisperCli": "whisper-cli" in bins,
            "hewnHelper": "hewn" in bins,
            "parakeetONNX": "sherpa-onnx-offline" in bins,
            "parakeetGGUF": "parakeet-cli" in bins,
            "parakeetCoreML": "parakeet-coreml-cli" in bins,
        },
        "whisperCpp": {"commit": WH_COMMIT, "tarballSha256": WH_SHA},
        "binaries": {b: {"sha256": sha(bundle / b)} for b in bins},
    }
    if not standalone_whisper_only:
        m["afterquill"] = {"commit": AQ_COMMIT, "tarballSha256": AQ_SHA}
    if "parakeet-cli" in bins:
        m["parakeetCpp"] = {
            "repo": "mudler/parakeet.cpp",
            "tag": "v0.6.1",
            "version": "0.6.1",
            "commit": PK_COMMIT,
            "tarballSha256": PK_SHA,
            "ggmlRepo": "ggml-org/ggml",
            "ggmlCommit": PK_GGML_COMMIT,
            "ggmlTarballSha256": PK_GGML_SHA,
            "license": "MIT",
            "sourceBuild": True,
            "serverBuilt": False,
        }
    (bundle / "manifest.json").write_text(json.dumps(m, indent=2) + "\n", encoding="utf-8")
    os.chmod(bundle / "manifest.json", 0o644)

with tempfile.TemporaryDirectory(prefix="windwake-smoke-selftest-") as td:
    tmp = Path(td)

    # 1. Full bundle (hewn + whisper-cli + optional Parakeet runtimes) with clean-env leak guard.
    full = tmp / "full"
    full.mkdir()
    make_exec(full / "whisper-cli", """#!/bin/sh
if [ -n "${OPENAI_API_KEY+set}" ] || [ -n "${OPENCODE_API_KEY+set}" ]; then exit 9; fi
echo "usage: whisper-cli [options]"
exit 0
""")
    make_exec(full / "hewn", """#!/bin/sh
if [ -n "${OPENAI_API_KEY+set}" ] || [ -n "${OPENCODE_API_KEY+set}" ]; then exit 9; fi
if [ "$1" = "--help" ]; then echo "hewn help"; exit 0; fi
if [ "$1" = "models" ] && [ "$2" = "list" ]; then
  printf '{"dataRoot":"/tmp","installed":[],"catalog":{"catalog":{"models":[{"id":"whisper-small-q5_1","kind":"speech"}]}}}\\n'
  exit 0
fi
exit 1
""")
    make_exec(full / "sherpa-onnx-offline", "#!/bin/sh\necho 'usage: sherpa-onnx-offline'\nexit 0\n")
    make_exec(full / "parakeet-cli", """#!/bin/sh
if [ -n "${OPENAI_API_KEY+set}" ] || [ -n "${OPENCODE_API_KEY+set}" ]; then exit 9; fi
if [ "$1" = "--version" ]; then echo "parakeet-cli 0.6.1"; exit 0; fi
if [ "$1" = "transcribe" ]; then
  printf '{"text":"open calculator","frame_sec":0.08,"words":[],"tokens":[]}\\n'
  exit 0
fi
echo "usage: parakeet-cli transcribe --model <m.gguf> --input <wav|-> --json" >&2
exit 2
""")
    make_exec(full / "parakeet-coreml-cli", "#!/bin/sh\necho 'usage: parakeet-coreml-cli'\nexit 0\n")
    write_manifest(full, ["hewn", "whisper-cli", "sherpa-onnx-offline", "parakeet-cli", "parakeet-coreml-cli"])
    fake_gguf = tmp / "fake.gguf"
    fake_gguf.write_bytes(b"GGUF")
    fake_wav = tmp / "fake.wav"
    fake_wav.write_bytes(b"RIFF")

    env = os.environ.copy()
    env["OPENAI_API_KEY"] = "SECRET_SHOULD_BE_STRIPPED"
    env["OPENCODE_API_KEY"] = "SECRET_SHOULD_BE_STRIPPED"
    r = subprocess.run(
        [
            str(smoke), "--bundle", str(full), "--expected-arch", "x86_64",
            "--require-parakeet", "--gguf-fixture", str(fake_gguf), str(fake_wav),
            "--skip-codesign", "--skip-relocation",
        ],
        env=env, capture_output=True, text=True,
    )
    if r.returncode != 0:
        print(r.stdout, r.stderr, file=sys.stderr)
        sys.exit(1)
    print(r.stdout.strip())

    # 2. Standalone whisper-cli-only bundle (no hewn required) passes without --require-parakeet,
    #    and MUST fail when --require-parakeet is enforced.
    solo = tmp / "solo"
    solo.mkdir()
    make_exec(solo / "whisper-cli", "#!/bin/sh\necho 'usage: whisper-cli'\nexit 0\n")
    write_manifest(solo, ["whisper-cli"], standalone_whisper_only=True)
    r2 = subprocess.run(
        [str(smoke), "--bundle", str(solo), "--expected-arch", "x86_64", "--skip-codesign", "--skip-relocation"],
        env=env, capture_output=True, text=True,
    )
    if r2.returncode != 0:
        print(r2.stdout, r2.stderr, file=sys.stderr)
        sys.exit(1)
    print(r2.stdout.strip())
    r3 = subprocess.run(
        [
            str(smoke), "--bundle", str(solo), "--expected-arch", "x86_64",
            "--require-parakeet", "--skip-codesign", "--skip-relocation",
        ],
        env=env, capture_output=True, text=True,
    )
    if r3.returncode == 0:
        print("FAIL --require-parakeet unexpectedly accepted whisper-only bundle", file=sys.stderr)
        sys.exit(1)
    print("PASS --require-parakeet rejected whisper-only bundle")

print("PASS check-speech-bundle-smoke self-test")
PY
}

if (( SELF_TEST )); then
  run_self_test
  exit 0
fi

if [[ -z "$BUNDLE_DIR" ]]; then
  if [[ -d "$ROOT/.build/Windwake.app/Contents/Resources/speech" ]]; then
    BUNDLE_DIR="$ROOT/.build/Windwake.app/Contents/Resources/speech"
  elif [[ -d "$ROOT/.build/speech-bundle" ]]; then
    BUNDLE_DIR="$ROOT/.build/speech-bundle"
  else
    echo "error: supply --bundle DIR (or build Windwake.app / .build/speech-bundle first)" >&2
    exit 2
  fi
fi

smoke_bundle "$BUNDLE_DIR"
