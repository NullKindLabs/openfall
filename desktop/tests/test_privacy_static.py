"""Static privacy and safety audit over the desktop source tree."""

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PKG = ROOT / "windwake_desktop"


def python_files(subdir=""):
    base = PKG / subdir if subdir else PKG
    return sorted(path for path in base.rglob("*.py"))


def read(path):
    return path.read_text(encoding="utf-8")


def test_no_shell_execution_or_dynamic_code():
    forbidden = [
        re.compile(r"\bshell\s*=\s*True\b"),
        re.compile(r"\bos\.system\s*\("),
        re.compile(r"\bos\.popen\s*\("),
        re.compile(r"\bsubprocess\.getoutput\s*\("),
        re.compile(r"\bsubprocess\.getstatusoutput\s*\("),
        re.compile(r"(?<![.\w])eval\s*\("),
        re.compile(r"(?<![.\w])exec\s*\("),
        re.compile(r"\bimport\s+(pickle|marshal)\b"),
        re.compile(r"\bfrom\s+(pickle|marshal)\s+import\b"),
        re.compile(r"\b(?:pickle|marshal)\.loads?\s*\("),
        re.compile(r"\bos\.exec"),
    ]
    offenders = []
    for path in python_files():
        text = read(path)
        for pattern in forbidden:
            if pattern.search(text):
                offenders.append((str(path.relative_to(ROOT)), pattern.pattern))
    assert offenders == [], offenders


def test_every_subprocess_uses_argument_lists_and_no_shell():
    # All helper launches pass argv lists (shell=False by default or explicit) and local speech
    # strips credential variables from the environment.
    for path in python_files():
        text = read(path)
        for match in re.finditer(r"subprocess\.(Popen|run|check_output|call)\s*\(([^)]*)", text, re.S):
            head = match.group(2)
            assert "shell=True" not in head, path
            # Calls use positional argv variable/list, never a bare shell string.
            assert re.search(r"\[\s*\"|argv|tool|cmd|launcher", head), (path, head[:160])
    speech = read(PKG / "core" / "speech.py")
    assert "sanitized_subprocess_env" in speech and "shell=False" in speech
    audio = read(PKG / "platform" / "audio.py")
    assert "sanitized_subprocess_env" in audio and "shell=False" in audio
    assert "shell=True" not in audio


def test_no_model_to_shell_step_exists():
    types = read(PKG / "core" / "types.py")
    engine = read(PKG / "core" / "engine.py")
    # AgentStep only has typed fields; no command/script/shell field or step.
    step_block = types[types.index("class AgentStep:") : types.index("def validate_url_text")]
    assert "shell" not in step_block
    assert "command" not in step_block and "script" not in step_block
    assert 'if kind == "shell"' not in engine and '"do":"shell"' not in engine.split("SYSTEM =")[1].split('"""')[0]


def test_adapters_and_speech_have_no_network_includes():
    for name in ("linux.py", "linux_x11.py", "linux_portals.py", "apps_linux.py", "windows.py", "audio.py", "base.py"):
        text = read(PKG / "platform" / name)
        for token in ("import socket", "import http.client", "urllib.request", "import requests", "from ..core.providers import", "from ..core import providers", "httpx"):
            assert token not in text, (name, token)
    for name in ("speech.py",):
        text = read(PKG / "core" / name)
        for token in ("http.client", "urllib.request", "import socket", "requests", "import ssl"):
            assert token not in text, (name, token)
    # Only the provider module performs AI HTTP requests; only Linux portals touch D-Bus.
    for path in python_files():
        text = read(path)
        if path.name != "providers.py":
            assert "http.client" not in text, path
        if path.name != "linux_portals.py" and path.name != "linux.py":
            assert "Gio.DBusConnection" not in text and "bus_get_sync" not in text, path


def test_no_screenshot_or_audio_recording_in_background():
    for path in python_files("platform"):
        text = read(path)
        for token in ("ImageGrab", "mss.", "import mss", "pyscreenshot", "grabWindow", "BitmapFrom", "Gdiplus", "CGDisplayCreateImage", "PIL"):
            assert token not in text, (path.name, token)
    # Recording only starts from explicit user-facing methods; no timers start it at import/startup.
    controller = read(PKG / "ui" / "controller.py")
    assert "start_recording(" in controller
    assert controller.count("self.speech.start_recording()") == 2  # main listen + settings test only
    assert "SpeechService(" in controller
    # No always-on wake phrase implementation is claimed in code.
    voice = read(PKG / "ui" / "settings_dialog.py")
    assert "Always-on wake phrase" in voice and "not available" in voice


def test_preferences_have_no_secret_fields_and_redaction_is_used():
    storage = read(PKG / "core" / "storage.py")
    prefs_block = storage[storage.index("class Preferences") : storage.index("class PreferencesStore")]
    for token in ("api_key", "secret", "token\"", "credential", "password"):
        assert token not in prefs_block.lower(), token
    providers = read(PKG / "core" / "providers.py")
    assert "SecretValue" in providers and "redact(" in providers
    # No raw secret in errors/log prints.
    for path in python_files():
        text = read(path)
        assert "print(" not in text or path.name in ("cli.py",), path
    assert "Authorization" in providers
    # Key storage implementations never write to plain files.
    secrets = read(PKG / "platform" / "secrets.py")
    assert "open(" not in secrets and "write_text" not in secrets and "write_bytes" not in secrets


def test_no_background_screen_polling_or_watchers():
    # Platform/UI code may only loop forever inside blocking request/event workers.
    for path in list(python_files("platform")) + list(python_files("ui")):
        text = read(path)
        for match in re.finditer(r"while\s+True\s*:", text):
            context = text[max(0, match.start() - 300) : match.start() + 250]
            allowed = (
                (path.name == "windows.py" and "self._queue.get" in context)
                or (path.name == "audio.py" and "stopping" in context)
                or (path.name == "hotkeys.py" and "running" in context)
            )
            if not allowed:
                raise AssertionError(f"unexpected while True loop in {path.relative_to(ROOT)}: {context[-200:]}")
    for path in python_files("platform"):
        text = read(path)
        assert "QTimer" not in text, path
    controller = read(PKG / "ui" / "controller.py")
    assert controller.count("QTimer(self)") == 2  # speech elapsed timer + one-shot preview grace timer
    assert "self._speech_timer.stop()" in controller
    # The speech elapsed timer only runs while recording and stops itself at the 30 s cap.
    assert "MAX_RECORDING_SECONDS" in read(PKG / "core" / "speech.py")
    # No polling of screen or clipboard APIs outside explicit observe()/perform() calls.
    for path in python_files("platform"):
        text = read(path)
        assert "pynput" not in text and "keyboard.Listener" not in text and "mouse.Listener" not in text


def test_readme_and_build_docs_document_honest_limits():
    build = read(ROOT / "BUILD.md")
    readme = read(ROOT / "README.md")
    combined = build + "\n" + readme
    for topic in ("AT-SPI", "UI Automation", "RemoteDesktop", "Keyring", "Credential Manager", "whisper", "build", "test", "package"):
        assert topic.lower() in combined.lower(), topic
    assert "not a sandbox" in combined.lower() or "guard against mistakes" in combined.lower()
    assert "elevated" in combined.lower()
    assert "wake phrase" in combined.lower() or "always-on" in combined.lower()
