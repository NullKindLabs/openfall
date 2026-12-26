#!/usr/bin/env bash
# Offline regression suite for Windwake packaging scripts (`build-app.sh` and `build-dmg.sh`).
# Runs on Linux and macOS without Swift, Xcode, network access, or live signing certificates.
# Exercises the real script logic inside an isolated temp directory with stubbed macOS tools.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"

python3 - "$ROOT" <<'PY'
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(sys.argv[1])
EXPECTED_AQ_COMMIT = "239b15ed9c092bc8967129fcafaa9145851d11b5"
EXPECTED_AQ_SHA = "24ea61d9fd631f47a38a9f1539e63140926df66173e375fc3c706eab1411c803"
EXPECTED_WH_COMMIT = "96ec4d9823e9d0211944172da35f9f29134af990"
EXPECTED_WH_SHA = "4d46e659151f31535b3947e322a58b0c604d3cbe93dfb284294e989a19d25ad7"
EXPECTED_PK_COMMIT = "5c9b0fbbd8e611d88e47d7e1ebae9bca9b447e8f"
EXPECTED_PK_SHA = "a6544898a6721a9ab54a8af37362cb9a79a8b50feaf16a597091790a8874debe"
EXPECTED_PK_GGML_COMMIT = "e705c5fed490514458bdd2eaddc43bd098fcce9b"
EXPECTED_PK_GGML_SHA = "77eacb7cc20c2e47ffbaa5a69fe6f9fd9da0bea2a6431b7fae1a8283cb2c4e43"
CERT_FP = "0123456789ABCDEF0123456789ABCDEF01234567"

failures = 0

def check(ok: bool, label: str, detail: str = "") -> None:
    global failures
    if ok:
        print(f"PASS {label}")
    else:
        suffix = f" ({detail})" if detail else ""
        print(f"FAIL {label}{suffix}", file=sys.stderr)
        failures += 1

def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()

def write_exec(path: Path, body: str) -> None:
    path.write_text(body, encoding="utf-8")
    os.chmod(path, 0o755)

def make_speech_bundle(dest: Path, sig: str, arch: str = "arm64", include_parakeet: bool = True) -> dict:
    if dest.exists():
        shutil.rmtree(dest)
    dest.mkdir(parents=True)
    names = ["hewn", "whisper-cli", "hewn-whisper-helper"]
    if include_parakeet:
        names.append("parakeet-cli")
    for name in names:
        p = dest / name
        write_exec(p, f"#!/bin/sh\n# mock {name}\n# SIG:{sig}\nexit 0\n")
    (dest / "LICENSES.txt").write_text(
        f"MIT\nparakeet.cpp v0.6.1\nggml {EXPECTED_PK_GGML_COMMIT}\n",
        encoding="utf-8",
    )
    os.chmod(dest / "LICENSES.txt", 0o644)
    manifest = {
        "schemaVersion": 1,
        "product": "Windwake",
        "transcriptionOnly": True,
        "weightsBundled": False,
        "platform": "macos",
        "arch": arch,
        "runtimes": {
            "whisperCli": True,
            "hewnHelper": True,
            "parakeetONNX": False,
            "parakeetGGUF": include_parakeet,
            "parakeetCoreML": False,
        },
        "afterquill": {"commit": EXPECTED_AQ_COMMIT, "tarballSha256": EXPECTED_AQ_SHA},
        "whisperCpp": {"commit": EXPECTED_WH_COMMIT, "tarballSha256": EXPECTED_WH_SHA},
        "binaries": {
            name: {"sha256": sha256_file(dest / name)}
            for name in names
        },
    }
    if include_parakeet:
        manifest["parakeetCpp"] = {
            "repo": "mudler/parakeet.cpp",
            "tag": "v0.6.1",
            "version": "0.6.1",
            "commit": EXPECTED_PK_COMMIT,
            "tarballSha256": EXPECTED_PK_SHA,
            "ggmlRepo": "ggml-org/ggml",
            "ggmlCommit": EXPECTED_PK_GGML_COMMIT,
            "ggmlTarballSha256": EXPECTED_PK_GGML_SHA,
            "license": "MIT",
            "sourceBuild": True,
            "serverBuilt": False,
        }
    (dest / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    os.chmod(dest / "manifest.json", 0o644)
    return manifest

def prepare_workspace(tmp: Path) -> tuple[Path, Path, Path]:
    repo = tmp / "repo"
    scripts = repo / "scripts"
    stubs = tmp / "stubs"
    state = tmp / "state"
    scripts.mkdir(parents=True)
    stubs.mkdir(parents=True)
    state.mkdir(parents=True)

    # Copy real scripts verbatim except rewriting hardcoded macOS absolute tool paths to PATH stubs.
    for name in ("build-app.sh", "build-dmg.sh"):
        text = (ROOT / "scripts" / name).read_text(encoding="utf-8")
        text = (
            text.replace("/usr/libexec/PlistBuddy", "PlistBuddy")
            .replace("/usr/bin/plutil", "plutil")
            .replace("/usr/bin/lipo", "lipo")
            .replace("/usr/sbin/lsof", "lsof")
        )
        # On Linux, test build-dmg.sh logic with stubbed Darwin utilities.
        if name == "build-dmg.sh":
            text = text.replace('"$(uname -s)" != "Darwin"', '"${MOCK_UNAME:-$(uname -s)}" != "Darwin"')
        write_exec(scripts / name, text)

    # Copy verify-speech-bundle.sh untouched, plus a stubbed wrapper? Better: run real script with
    # --skip-relocation only? No, on Linux ldd fails on shell scripts, so pass a real stub ldd on PATH.
    shutil.copy2(ROOT / "scripts/verify-speech-bundle.sh", scripts / "verify-speech-bundle.sh")
    os.chmod(scripts / "verify-speech-bundle.sh", 0o755)

    write_exec(scripts / "generate-icon.swift", "#!/bin/sh\nprintf 'ICON' > \"$1\"\n")
    write_exec(
        stubs / "swift",
        f"""#!/usr/bin/env python3
import os, sys
from pathlib import Path
args = sys.argv[1:]
bin_dir = Path({str(repo / '.build/release')!r})
if "--show-bin-path" in args:
    print(bin_dir)
    sys.exit(0)
bin_dir.mkdir(parents=True, exist_ok=True)
exe = bin_dir / "Openfall"
exe.write_bytes(b"#!/bin/sh\\nexit 0\\n")
os.chmod(exe, 0o755)
""",
    )
    write_exec(
        stubs / "security",
        """#!/usr/bin/env python3
import os
ident = os.environ.get("MOCK_IDENTITY", "")
if ident:
    print(f'  1) {ident} "Openfall Local Signing"')
""",
    )
    write_exec(
        stubs / "codesign",
        """#!/usr/bin/env python3
import os, re, sys
from pathlib import Path

log_file = Path(os.environ["MOCK_CODESIGN_LOG"])
args = sys.argv[1:]
with log_file.open("a", encoding="utf-8") as f:
    f.write(" ".join(args) + "\\n")

def read_sig(path: Path) -> str:
    if path.is_dir():
        return "dir"
    m = re.search(rb"# SIG:([^\\n]+)", path.read_bytes())
    return m.group(1).decode("utf-8") if m else ""

if "--force" in args:
    idx = args.index("--sign")
    identity = args[idx + 1]
    target = Path(args[-1])
    if target.is_file():
        data = target.read_bytes()
        new_data = re.sub(rb"# SIG:[^\\n]*", f"# SIG:{identity}".encode("utf-8"), data)
        if new_data == data:
            new_data += f"\\n# SIG:{identity}\\n".encode("utf-8")
        target.write_bytes(new_data)
    sys.exit(0)

if "--verify" in args:
    target = Path(args[-1])
    sig = read_sig(target)
    if not sig and target.is_file():
        sys.exit(1)
    if "-R" in args:
        req = args[args.index("-R") + 1]
        m = re.search(r'certificate leaf = H"([0-9A-Fa-f]{40})"', req)
        if not m or sig.upper() != m.group(1).upper():
            sys.exit(1)
    sys.exit(0)

if "-dv" in args:
    target = Path(args[-1])
    sig = read_sig(target)
    if sig == "-":
        print("Signature=adhoc", file=sys.stderr)
    elif sig:
        print(f"Authority={sig}", file=sys.stderr)
    sys.exit(0)

sys.exit(0)
""",
    )
    write_exec(
        stubs / "PlistBuddy",
        """#!/usr/bin/env python3
import plistlib, re, sys
from pathlib import Path

cmd = sys.argv[sys.argv.index("-c") + 1]
plist_path = Path(sys.argv[-1])
data = plistlib.loads(plist_path.read_bytes())
m_set = re.match(r"Set :(\\S+) (.+)", cmd)
m_print = re.match(r"Print :(\\S+)", cmd)
if m_set:
    data[m_set.group(1)] = m_set.group(2)
    plist_path.write_bytes(plistlib.dumps(data))
elif m_print:
    key = m_print.group(1)
    if key not in data:
        print(f"Print: Entry, :{key}, Does Not Exist", file=sys.stderr)
        sys.exit(1)
    print(data[key])
else:
    sys.exit(2)
""",
    )
    write_exec(stubs / "plutil", "#!/bin/sh\nexit 0\n")
    write_exec(stubs / "lsof", "#!/bin/sh\nexit 1\n")
    write_exec(stubs / "lipo", "#!/bin/sh\necho arm64\n")
    write_exec(stubs / "ldd", "#!/bin/sh\necho 'not a dynamic executable'\n")
    write_exec(stubs / "ditto", "#!/bin/sh\ncp -R \"$1\" \"$2\"\n")
    write_exec(stubs / "shasum", "#!/bin/sh\nshift; shift; exec sha256sum \"$@\"\n")
    write_exec(
        stubs / "stat",
        """#!/usr/bin/env python3
import os, sys
print(os.stat(sys.argv[-1]).st_size)
""",
    )
    write_exec(
        stubs / "hdiutil",
        f"""#!/usr/bin/env python3
import os, shutil, sys
from pathlib import Path

cmd = sys.argv[1]
log_file = Path(os.environ.get("MOCK_HDIUTIL_LOG", "/dev/null"))
with log_file.open("a", encoding="utf-8") as f:
    f.write(" ".join(sys.argv[1:]) + "\\n")

if cmd == "create":
    src = Path(sys.argv[sys.argv.index("-srcfolder") + 1])
    out = Path(sys.argv[-1])
    out.parent.mkdir(parents=True, exist_ok=True)
    store = out.parent / (out.name + ".tree")
    if store.exists():
        shutil.rmtree(store)
    shutil.copytree(src, store, symlinks=True)
    out.write_bytes(b"MOCKDMG")
elif cmd == "verify":
    sys.exit(0 if Path(sys.argv[-1]).exists() else 1)
elif cmd == "attach":
    dmg = Path(sys.argv[2])
    mnt = Path(sys.argv[sys.argv.index("-mountpoint") + 1])
    store = dmg.parent / (dmg.name + ".tree")
    if mnt.exists():
        shutil.rmtree(mnt)
    shutil.copytree(store, mnt, symlinks=True)
    # Mark read-only so write test fails as expected on real macOS.
    os.chmod(mnt, 0o555)
elif cmd == "detach":
    mnt = Path(sys.argv[2])
    if mnt.exists():
        os.chmod(mnt, 0o755)
        shutil.rmtree(mnt)
""",
    )
    return repo, stubs, state

def run_env(stubs: Path, state: Path, extra: dict) -> dict:
    env = os.environ.copy()
    env["PATH"] = f"{stubs}:{env['PATH']}"
    env["MOCK_CODESIGN_LOG"] = str(state / "codesign.log")
    env["MOCK_HDIUTIL_LOG"] = str(state / "hdiutil.log")
    env.update(extra)
    return env

def main() -> None:
    with tempfile.TemporaryDirectory(prefix="windwake-packaging-offline-") as td:
        tmp = Path(td)
        repo, stubs, state = prepare_workspace(tmp)
        cs_log = state / "codesign.log"
        hd_log = state / "hdiutil.log"

        # 1. Valid ad-hoc cached bundle reused with ad-hoc signing: NO re-sign, manifest untouched.
        adhoc_bundle = tmp / "speech-adhoc"
        orig_manifest = make_speech_bundle(adhoc_bundle, sig="-")
        cs_log.write_text("", encoding="utf-8")
        r = subprocess.run(
            [str(repo / "scripts/build-app.sh")],
            env=run_env(stubs, state, {"WINDWAKE_SPEECH_DIR": str(adhoc_bundle) + "/"}),
            capture_output=True, text=True,
        )
        check(r.returncode == 0, "build-app reuses valid ad-hoc WINDWAKE_SPEECH_DIR", r.stderr)
        log = cs_log.read_text(encoding="utf-8")
        speech_resigns = [ln for ln in log.splitlines() if "--force" in ln and "/Contents/Resources/speech/" in ln]
        check(not speech_resigns, "build-app skips unnecessary re-sign for matching ad-hoc bundle", "\n".join(speech_resigns))
        staged_manifest = json.loads((repo / ".build/Windwake.app/Contents/Resources/speech/manifest.json").read_text(encoding="utf-8"))
        check(staged_manifest == orig_manifest, "build-app preserves manifest.json byte semantics when no re-sign occurs")

        # 2. Valid ad-hoc cached bundle reused with Openfall Local Signing cert: re-signs + updates manifest hashes.
        cs_log.write_text("", encoding="utf-8")
        r = subprocess.run(
            [str(repo / "scripts/build-app.sh")],
            env=run_env(stubs, state, {"WINDWAKE_SPEECH_DIR": str(adhoc_bundle), "MOCK_IDENTITY": CERT_FP}),
            capture_output=True, text=True,
        )
        check(r.returncode == 0, "build-app re-signs ad-hoc cache for certificate identity and passes final verify", r.stderr)
        log = cs_log.read_text(encoding="utf-8")
        speech_resigns = [ln for ln in log.splitlines() if "--force" in ln and "/Contents/Resources/speech/" in ln]
        check(len(speech_resigns) == 4, "build-app re-signs all 4 mismatched speech binaries", f"count={len(speech_resigns)}")
        staged_speech = repo / ".build/Windwake.app/Contents/Resources/speech"
        resigned_manifest = json.loads((staged_speech / "manifest.json").read_text(encoding="utf-8"))
        hashes_match = all(
            resigned_manifest["binaries"][name]["sha256"] == sha256_file(staged_speech / name)
            for name in ("hewn", "whisper-cli", "hewn-whisper-helper", "parakeet-cli")
        )
        check(hashes_match, "build-app updates manifest.json SHA-256s to match re-signed binaries")
        mode = stat.S_IMODE(os.lstat(staged_speech / "manifest.json").st_mode)
        check((mode & 0o022) == 0, "updated manifest.json is not group/other-writable", oct(mode))

        # 3. Cached bundle already matching certificate fingerprint: NO re-sign.
        cert_bundle = tmp / "speech-cert"
        make_speech_bundle(cert_bundle, sig=CERT_FP)
        cs_log.write_text("", encoding="utf-8")
        r = subprocess.run(
            [str(repo / "scripts/build-app.sh")],
            env=run_env(stubs, state, {"WINDWAKE_SPEECH_DIR": str(cert_bundle), "MOCK_IDENTITY": CERT_FP}),
            capture_output=True, text=True,
        )
        check(r.returncode == 0, "build-app reuses bundle matching certificate fingerprint", r.stderr)
        log = cs_log.read_text(encoding="utf-8")
        speech_resigns = [ln for ln in log.splitlines() if "--force" in ln and "/Contents/Resources/speech/" in ln]
        check(not speech_resigns, "build-app skips re-sign when leaf cert fingerprint matches")

        # 4. Tampered cached bundle MUST fail BEFORE any codesign call on speech binaries.
        tampered = tmp / "speech-tampered"
        make_speech_bundle(tampered, sig="-")
        (tampered / "whisper-cli").write_text("#!/bin/sh\necho tampered\n# SIG:-\n", encoding="utf-8")
        os.chmod(tampered / "whisper-cli", 0o755)
        cs_log.write_text("", encoding="utf-8")
        r = subprocess.run(
            [str(repo / "scripts/build-app.sh")],
            env=run_env(stubs, state, {"WINDWAKE_SPEECH_DIR": str(tampered), "MOCK_IDENTITY": CERT_FP}),
            capture_output=True, text=True,
        )
        check(r.returncode != 0, "build-app rejects tampered WINDWAKE_SPEECH_DIR")
        log = cs_log.read_text(encoding="utf-8")
        check("codesign" not in log and "--force" not in log, "build-app fails before any codesign mutation on tampered bundle", log)

        # 5. Symlinked WINDWAKE_SPEECH_DIR MUST fail before copy/codesign.
        link_dir = tmp / "speech-link"
        link_dir.symlink_to(adhoc_bundle)
        cs_log.write_text("", encoding="utf-8")
        r = subprocess.run(
            [str(repo / "scripts/build-app.sh")],
            env=run_env(stubs, state, {"WINDWAKE_SPEECH_DIR": str(link_dir)}),
            capture_output=True, text=True,
        )
        check(r.returncode != 0, "build-app rejects symlinked WINDWAKE_SPEECH_DIR")
        check(cs_log.read_text(encoding="utf-8") == "", "build-app does not invoke codesign on symlinked speech dir")

        # 5b. Whisper-only cached bundle (missing Parakeet runtime) MUST fail before codesign.
        no_pk_bundle = tmp / "speech-no-parakeet"
        make_speech_bundle(no_pk_bundle, sig="-", include_parakeet=False)
        cs_log.write_text("", encoding="utf-8")
        r = subprocess.run(
            [str(repo / "scripts/build-app.sh")],
            env=run_env(stubs, state, {"WINDWAKE_SPEECH_DIR": str(no_pk_bundle)}),
            capture_output=True, text=True,
        )
        check(r.returncode != 0, "build-app rejects Whisper-only WINDWAKE_SPEECH_DIR lacking Parakeet runtime")
        check(cs_log.read_text(encoding="utf-8") == "", "build-app does not invoke codesign when Parakeet runtime is missing")

        # 6. build-dmg.sh succeeds WITH NSScreenCaptureUsageDescription, preserving identity.
        dist = tmp / "dist"
        hd_log.write_text("", encoding="utf-8")
        r = subprocess.run(
            [str(repo / "scripts/build-dmg.sh")],
            env=run_env(stubs, state, {"MOCK_UNAME": "Darwin", "DIST_DIR": str(dist)}),
            capture_output=True, text=True,
        )
        check(r.returncode == 0, "build-dmg packages Windwake.app with NSScreenCaptureUsageDescription", r.stderr)
        check((dist / "Windwake-0.0.1-arm64.dmg").is_file(), "build-dmg emits Windwake-0.0.1-arm64.dmg")
        check((dist / "SHA256SUMS.txt").is_file(), "build-dmg emits SHA256SUMS.txt")
        check('-volname Windwake ' in hd_log.read_text(encoding="utf-8"), "build-dmg uses Windwake volume name")

        import plistlib
        plist_path = repo / ".build/Windwake.app/Contents/Info.plist"
        plist = plistlib.loads(plist_path.read_bytes())
        check(plist["CFBundleIdentifier"] == "app.openfall.desktop", "build-app preserves CFBundleIdentifier")
        check(plist["CFBundleExecutable"] == "Openfall", "build-app preserves CFBundleExecutable")
        check(plist["CFBundleName"] == "Windwake" and plist["CFBundleDisplayName"] == "Windwake", "build-app sets Windwake bundle names")
        plist["NSScreenCaptureUsageDescription"] = "Optional live capture when explicitly approved."
        plist_path.write_bytes(plistlib.dumps(plist))
        r = subprocess.run(
            [str(repo / "scripts/build-dmg.sh")],
            env=run_env(stubs, state, {"MOCK_UNAME": "Darwin", "DIST_DIR": str(dist)}),
            capture_output=True, text=True,
        )
        check(r.returncode == 0, "build-dmg allows optional NSScreenCaptureUsageDescription", r.stderr)

        # 7. build-dmg.sh still rejects broken upgrade identity.
        plist["CFBundleIdentifier"] = "com.example.wrong"
        plist_path.write_bytes(plistlib.dumps(plist))
        r = subprocess.run(
            [str(repo / "scripts/build-dmg.sh")],
            env=run_env(stubs, state, {"MOCK_UNAME": "Darwin", "DIST_DIR": str(dist)}),
            capture_output=True, text=True,
        )
        check(r.returncode != 0, "build-dmg rejects mismatched CFBundleIdentifier")

    if failures:
        print(f"\n{failures} packaging regression check(s) failed", file=sys.stderr)
        sys.exit(1)
    print("\nAll offline packaging regression checks passed")

if __name__ == "__main__":
    main()
PY
