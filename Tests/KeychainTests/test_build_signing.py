#!/usr/bin/env python3
"""Offline tests for stable/ad-hoc signing selection in scripts/build-app.sh.

Uses only temporary copies and stubbed macOS tools; never reads live signing
certificates, Keychain items, or credentials.
"""

from __future__ import annotations

import os
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CERT1 = "0123456789ABCDEF0123456789ABCDEF01234567"
CERT2 = "11223344556677889900AABBCCDDEEFF00112233"
CERT3 = "89ABCDEF0123456789ABCDEF0123456789ABCDEF"

failures = 0


def check(ok: bool, label: str, detail: str = "") -> None:
    global failures
    if ok:
        print(f"PASS {label}")
    else:
        suffix = f" ({detail})" if detail else ""
        print(f"FAIL {label}{suffix}", file=sys.stderr)
        failures += 1


def write_exec(path: Path, body: str) -> None:
    path.write_text(body, encoding="utf-8")
    os.chmod(path, 0o755)


def prepare_workspace(tmp: Path) -> tuple[Path, Path, Path]:
    repo = tmp / "repo"
    scripts = repo / "scripts"
    stubs = tmp / "stubs"
    state = tmp / "state"
    scripts.mkdir(parents=True)
    stubs.mkdir(parents=True)
    state.mkdir(parents=True)

    text = (ROOT / "scripts/build-app.sh").read_text(encoding="utf-8")
    text = (
        text.replace("/usr/libexec/PlistBuddy", "PlistBuddy")
        .replace("/usr/bin/plutil", "plutil")
        .replace("/usr/sbin/lsof", "lsof")
    )
    write_exec(scripts / "build-app.sh", text)
    write_exec(scripts / "generate-icon.swift", "#!/bin/sh\nprintf 'ICON' > \"$1\"\n")

    write_exec(
        stubs / "swift",
        f"""#!/usr/bin/env python3
import os, sys
from pathlib import Path

args = sys.argv[1:]
config = "release"
if "-c" in args:
    config = args[args.index("-c") + 1]
bin_dir = Path({str(repo / ".build")!r}) / config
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
import os, sys
args = sys.argv[1:]
if args[:1] != ["find-identity"]:
    sys.exit(2)
fp = os.environ.get("MOCK_IDENTITY_FP", "")
if fp:
    name = os.environ.get("MOCK_IDENTITY_NAME", "Openfall Local Signing")
    print(f'  1) {fp} "{name}"')
""",
    )
    write_exec(
        stubs / "codesign",
        """#!/usr/bin/env python3
import os, sys
from pathlib import Path

log_file = Path(os.environ["MOCK_CODESIGN_LOG"])
args = sys.argv[1:]
with log_file.open("a", encoding="utf-8") as f:
    f.write(" ".join(args) + "\\n")
if "--force" in args:
    sys.exit(0)
if "--verify" in args:
    sys.exit(0)
if "-dv" in args:
    print("Signature=adhoc", file=sys.stderr)
    sys.exit(0)
sys.exit(0)
""",
    )
    write_exec(
        stubs / "PlistBuddy",
        """#!/usr/bin/env python3
import plistlib, sys
from pathlib import Path

args = sys.argv[1:]
if "-c" not in args:
    sys.exit(2)
cmd = args[args.index("-c") + 1]
path = Path(args[-1])
if cmd.startswith("Set :"):
    rest = cmd[len("Set :"):]
    key, _, value = rest.partition(" ")
    data = plistlib.loads(path.read_bytes())
    data[key] = value
    path.write_bytes(plistlib.dumps(data))
    sys.exit(0)
sys.exit(0)
""",
    )
    write_exec(stubs / "plutil", "#!/bin/sh\nexit 0\n")
    write_exec(stubs / "lsof", "#!/bin/sh\nexit 1\n")
    return repo, stubs, state


def run_build(
    repo: Path, stubs: Path, state: Path, extra_env: dict[str, str]
) -> tuple[subprocess.CompletedProcess[str], list[list[str]]]:
    log = state / "codesign.log"
    log.write_text("", encoding="utf-8")
    env = os.environ.copy()
    env["PATH"] = f"{stubs}:{env['PATH']}"
    env["SKIP_SPEECH_BUNDLE"] = "1"
    env["MOCK_CODESIGN_LOG"] = str(log)
    for key in (
        "WINDWAKE_SIGN_IDENTITY",
        "OPENFALL_SIGN_IDENTITY",
        "MOCK_IDENTITY_FP",
        "MOCK_IDENTITY_NAME",
    ):
        env.pop(key, None)
    env.update(extra_env)
    result = subprocess.run(
        [str(repo / "scripts/build-app.sh")],
        env=env,
        capture_output=True,
        text=True,
    )
    lines = [
        ln.split()
        for ln in log.read_text(encoding="utf-8").splitlines()
        if ln.strip()
    ]
    return result, lines


def force_calls(lines: list[list[str]]) -> list[list[str]]:
    return [args for args in lines if "--force" in args]


def sign_identity(args: list[str]) -> str | None:
    if "--sign" not in args:
        return None
    index = args.index("--sign")
    return args[index + 1] if index + 1 < len(args) else None


def has_identifier(args: list[str], identifier: str) -> bool:
    if "--identifier" not in args:
        return False
    index = args.index("--identifier")
    return index + 1 < len(args) and args[index + 1] == identifier


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="windwake-keychain-signing-") as td:
        tmp = Path(td)
        repo, stubs, state = prepare_workspace(tmp)

        # 1. Default lookup finds the preserved local stable identity.
        r, calls = run_build(
            repo,
            stubs,
            state,
            {"MOCK_IDENTITY_FP": CERT1, "MOCK_IDENTITY_NAME": "Openfall Local Signing"},
        )
        forced = force_calls(calls)
        check(r.returncode == 0, "stable local identity build succeeds", r.stderr)
        check(len(forced) == 1, "one final app signing call", str(calls))
        if len(forced) == 1:
            check(sign_identity(forced[0]) == CERT1, "default local identity fingerprint is used")
            check(
                has_identifier(forced[0], "app.openfall.desktop"),
                "final signing preserves explicit bundle identifier",
            )
        check("signing ad hoc" not in r.stderr, "stable signing emits no ad hoc warning")

        # 2. No certificate: ad hoc test build still succeeds with a clear Keychain warning.
        r, calls = run_build(repo, stubs, state, {})
        forced = force_calls(calls)
        check(r.returncode == 0, "ad hoc fallback still builds", r.stderr)
        if len(forced) == 1:
            check(sign_identity(forced[0]) == "-", "ad hoc fallback signs with '-'")
            check(
                has_identifier(forced[0], "app.openfall.desktop"),
                "ad hoc signing also uses preserved identifier",
            )
        else:
            check(False, "one final ad hoc signing call", str(calls))
        check("warning: signing ad hoc" in r.stderr, "ad hoc fallback warns about rebuild prompts")
        check("Keychain" in r.stderr, "ad hoc warning mentions Keychain prompts")

        # 3. Configured certificate name is resolved to its fingerprint.
        r, calls = run_build(
            repo,
            stubs,
            state,
            {
                "WINDWAKE_SIGN_IDENTITY": "Custom Stable Signing",
                "MOCK_IDENTITY_FP": CERT2,
                "MOCK_IDENTITY_NAME": "Custom Stable Signing",
            },
        )
        forced = force_calls(calls)
        check(r.returncode == 0, "configured stable signing name succeeds", r.stderr)
        if len(forced) == 1:
            check(sign_identity(forced[0]) == CERT2, "configured name resolves to fingerprint")
        else:
            check(False, "one final configured signing call", str(calls))
        check("signing ad hoc" not in r.stderr, "configured identity emits no ad hoc warning")

        # 4. Legacy OPENFALL_SIGN_IDENTITY alias works too.
        r, calls = run_build(
            repo,
            stubs,
            state,
            {
                "OPENFALL_SIGN_IDENTITY": "Legacy Stable Signing",
                "MOCK_IDENTITY_FP": CERT3,
                "MOCK_IDENTITY_NAME": "Legacy Stable Signing",
            },
        )
        forced = force_calls(calls)
        check(r.returncode == 0, "legacy signing identity env alias works", r.stderr)
        if len(forced) == 1:
            check(sign_identity(forced[0]) == CERT3, "legacy alias resolves identity")
        else:
            check(False, "one final legacy alias signing call", str(calls))

        # 5. A configured 40-character fingerprint can be passed directly.
        r, calls = run_build(
            repo,
            stubs,
            state,
            {"WINDWAKE_SIGN_IDENTITY": CERT3},
        )
        forced = force_calls(calls)
        check(r.returncode == 0, "configured fingerprint succeeds without lookup", r.stderr)
        if len(forced) == 1:
            check(sign_identity(forced[0]) == CERT3, "configured fingerprint is passed through")
        else:
            check(False, "one final fingerprint signing call", str(calls))

        # 6. A configured name that does not exist fails loudly, with no fallback.
        r, calls = run_build(
            repo,
            stubs,
            state,
            {
                "WINDWAKE_SIGN_IDENTITY": "Missing Stable Signing",
                "MOCK_IDENTITY_FP": CERT1,
                "MOCK_IDENTITY_NAME": "Openfall Local Signing",
            },
        )
        check(r.returncode != 0, "missing configured identity fails")
        check("not found" in r.stderr, "missing configured identity error is clear", r.stderr)
        check(not force_calls(calls), "missing configured identity never signs ad hoc", str(calls))

        # 7. Explicit '-' requests ad hoc even when a certificate exists.
        r, calls = run_build(
            repo,
            stubs,
            state,
            {
                "WINDWAKE_SIGN_IDENTITY": "-",
                "MOCK_IDENTITY_FP": CERT1,
                "MOCK_IDENTITY_NAME": "Openfall Local Signing",
            },
        )
        forced = force_calls(calls)
        check(r.returncode == 0, "explicit ad hoc override succeeds", r.stderr)
        if len(forced) == 1:
            check(sign_identity(forced[0]) == "-", "explicit '-' signs ad hoc")
        else:
            check(False, "one final explicit ad hoc signing call", str(calls))
        check("ad hoc as configured" in r.stderr, "explicit ad hoc warns about rebuild prompts")

    if failures:
        print(f"{failures} signing check(s) failed", file=sys.stderr)
        sys.exit(1)
    print("All build signing checks passed")


if __name__ == "__main__":
    main()
