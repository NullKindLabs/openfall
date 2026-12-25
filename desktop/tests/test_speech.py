import os
import stat
import sys
import threading
import time
import wave
from pathlib import Path

import pytest

from windwake_desktop.core.speech import (
    SpeechError,
    SpeechService,
    find_engine,
    find_model,
    sanitized_subprocess_env,
)
from windwake_desktop.platform.audio import LinuxRecorder, create_recorder

pytestmark = pytest.mark.skipif(sys.platform == "win32", reason="fixture CLI uses a POSIX shebang; Windows speech is covered by capability tests")


FAKE_WHISPER = r'''
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
record = os.environ.get("WINDWAKE_TEST_RECORD_FILE")
model = args[args.index("-m") + 1]
audio = args[args.index("-f") + 1]
out_prefix = args[args.index("-of") + 1]
language = args[args.index("-l") + 1]
mode = os.environ.get("WINDWAKE_FAKE_MODE", "ok")
if record:
    Path(record).write_text(json.dumps({
        "argv": args,
        "model": model,
        "audio_exists": os.path.isfile(audio),
        "language": language,
        "secret_in_env": any(k.endswith("API_KEY") for k in os.environ),
        "cwd": os.getcwd(),
    }), encoding="utf-8")
if mode == "fail":
    sys.stderr.write("boom secret sk-test-1234567890abcdef\n")
    sys.exit(3)
if mode == "sleep":
    import time
    for _ in range(100):
        time.sleep(0.05)
if mode == "empty":
    Path(out_prefix + ".txt").write_text("   \n", encoding="utf-8")
    sys.exit(0)
Path(out_prefix + ".txt").write_text("open calculator\n", encoding="utf-8")
'''


class FakeRecorder:
    available = True
    description = "Fake test microphone"

    def __init__(self, fail=False):
        self.started = False
        self.stopped = False
        self.aborted = False
        self.fail = fail
        self.path = None

    def start(self, path: Path) -> None:
        if self.fail:
            raise SpeechError("no device")
        self.started = True
        self.path = path
        path.write_bytes(b"RIFF" + b"\x00" * 40 + b"\x00" * 320)

    def stop(self) -> Path:
        self.stopped = True
        return self.path

    def abort(self) -> None:
        self.aborted = True
        if self.path is not None and self.path.exists():
            self.path.unlink()


@pytest.fixture
def fixture_engine(tmp_path, monkeypatch):
    script = tmp_path / "whisper-cli"
    script.write_text("#!" + sys.executable + "\n" + FAKE_WHISPER, encoding="utf-8")
    script.chmod(script.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    model = tmp_path / "ggml-test.bin"
    model.write_bytes(b"model-bytes")
    record = tmp_path / "record.json"
    monkeypatch.setenv("WINDWAKE_TEST_RECORD_FILE", str(record))
    return script, model, record


def make_service(fixture_engine, recorder=None):
    script, model, record = fixture_engine
    rec = recorder or FakeRecorder()
    service = SpeechService(
        engine_path=str(script),
        model_path=str(model),
        language="en",
        recorder_factory=lambda: rec,
        env={"PATH": os.environ.get("PATH", "")},
    )
    return service, rec, record


def test_find_engine_and_model_and_status(tmp_path, monkeypatch):
    script = tmp_path / "whisper-cli"
    script.write_text("#!/bin/sh\nexit 0\n")
    script.chmod(0o755)
    assert find_engine(str(script), env={}) == str(script)
    assert find_engine("", env={"PATH": str(tmp_path)}) == str(script)
    # A directory or non-executable file is not an engine.
    assert find_engine(str(tmp_path), env={}) is None
    noexec = tmp_path / "noexec"
    noexec.write_text("x")
    noexec.chmod(0o644)
    assert find_engine(str(noexec), env={}) is None
    model = tmp_path / "ggml.bin"
    model.write_bytes(b"x")
    assert find_model(str(model), env={}) == str(model)
    # Single model under WINDWAKE_HOME/models is auto-detected.
    monkeypatch.setenv("WINDWAKE_HOME", str(tmp_path / "home"))
    models = tmp_path / "home" / "models"
    models.mkdir(parents=True)
    (models / "ggml-small.bin").write_bytes(b"m")
    assert find_model("", env={}) == str(models / "ggml-small.bin")
    (models / "ggml-large.bin").write_bytes(b"m")
    assert find_model("", env={}) is None

    service = SpeechService(engine_path="", model_path="", env={"PATH": ""})
    status = service.status()
    assert status["ready"] is False and status["state"] == "needs_setup"
    with pytest.raises(SpeechError):
        service.start_recording()


def test_full_recording_transcription_and_privacy(fixture_engine, monkeypatch, tmp_path):
    monkeypatch.setenv("OPENCODE_API_KEY", "sk-should-not-leak-123456")
    service, rec, record = make_service(fixture_engine)
    status = service.status()
    assert status["ready"] is True and status["state"] == "ready"
    assert status["model_name"] == "ggml-test.bin"
    service.start_recording()
    assert service.is_recording
    assert service.elapsed_seconds() >= 0
    active_dir = service._active_dir
    active_wav = service._active_path
    assert active_dir is not None and active_wav is not None
    assert active_wav.is_file()
    assert (active_dir.stat().st_mode & 0o777) == 0o700
    text = service.stop_recording_and_transcribe()
    assert text == "open calculator"
    assert rec.stopped is True
    # Temporary WAV and its private directory are gone.
    assert not active_wav.exists()
    assert not active_dir.exists()
    assert service.is_recording is False and service.is_transcribing is False
    import json

    data = json.loads(record.read_text())
    assert data["audio_exists"] is True
    assert data["argv"][0] == "-m" and data["model"].endswith("ggml-test.bin")
    assert "-otxt" in data["argv"] and "-nt" in data["argv"]
    assert data["language"] == "en"
    assert data["secret_in_env"] is False
    # The helper's working directory is its own private temp directory.
    assert data["cwd"] != str(Path.cwd())


def test_failure_empty_output_and_secret_redaction(fixture_engine, monkeypatch, tmp_path):
    service, rec, record = make_service(fixture_engine)
    monkeypatch.setenv("WINDWAKE_FAKE_MODE", "fail")
    service.start_recording()
    with pytest.raises(SpeechError) as info:
        service.stop_recording_and_transcribe()
    message = str(info.value)
    assert "Local transcription failed" in message
    assert "sk-test-1234567890abcdef" not in message
    assert "<redacted>" in message
    # WAV is cleaned even on error.
    assert service._active_path is None
    monkeypatch.setenv("WINDWAKE_FAKE_MODE", "empty")
    service.start_recording()
    with pytest.raises(SpeechError) as info2:
        service.stop_recording_and_transcribe()
    assert "no text" in str(info2.value)


def test_cancel_and_timeout_paths(fixture_engine, monkeypatch, tmp_path):
    service, rec, record = make_service(fixture_engine)
    monkeypatch.setenv("WINDWAKE_FAKE_MODE", "sleep")
    cancel = threading.Event()
    service.start_recording()
    result = {}

    def worker():
        try:
            result["text"] = service.stop_recording_and_transcribe(cancel_event=cancel)
        except SpeechError as exc:
            result["error"] = str(exc)

    thread = threading.Thread(target=worker)
    thread.start()
    time.sleep(0.25)
    cancel.set()
    thread.join(timeout=4)
    assert not thread.is_alive()
    assert "cancelled" in result.get("error", "").lower()
    assert service.is_transcribing is False
    # cancel while recording aborts and removes temp files.
    monkeypatch.setenv("WINDWAKE_FAKE_MODE", "ok")
    service.start_recording()
    directory = service._active_dir
    service.cancel_recording()
    assert rec.aborted is True
    assert service.is_recording is False
    assert not directory.exists()


def test_recorder_start_failure_and_missing_audio(fixture_engine):
    failing = FakeRecorder(fail=True)
    service, _, _ = make_service(fixture_engine, recorder=failing)
    with pytest.raises(SpeechError) as info:
        service.start_recording()
    assert "Could not start the microphone" in str(info.value)
    assert service.is_recording is False

    class EmptyRecorder(FakeRecorder):
        def start(self, path: Path) -> None:
            self.path = path
            path.write_bytes(b"")

    service2, _, _ = make_service(fixture_engine, recorder=EmptyRecorder())
    service2.start_recording()
    with pytest.raises(SpeechError) as info2:
        service2.stop_recording_and_transcribe()
    assert "No audio was captured" in str(info2.value)


def test_sanitized_env_strips_credentials(monkeypatch):
    monkeypatch.setenv("OPENCODE_API_KEY", "secret1")
    monkeypatch.setenv("OPENAI_API_KEY", "secret2")
    monkeypatch.setenv("WINDWAKE_CLOUD_API_KEY", "secret3")
    monkeypatch.setenv("MY_TOKEN", "secret4")
    monkeypatch.setenv("SAFE_VAR", "visible")
    env = sanitized_subprocess_env()
    assert "OPENCODE_API_KEY" not in env and "OPENAI_API_KEY" not in env
    assert "WINDWAKE_CLOUD_API_KEY" not in env and "MY_TOKEN" not in env
    assert env["SAFE_VAR"] == "visible"
    env2 = sanitized_subprocess_env({"EXTRA": "1"})
    assert env2["EXTRA"] == "1"


@pytest.mark.skipif(sys.platform == "win32", reason="Linux audio backend test")
def test_linux_recorder_capability_and_optional_real_capture():
    recorder = create_recorder()
    assert isinstance(recorder, LinuxRecorder)
    has_tool = recorder.available
    assert isinstance(recorder.description, str) and recorder.description
    if not has_tool:
        with pytest.raises(SpeechError):
            recorder.start(Path("/tmp/should-not-exist.wav"))
        return
    if os.environ.get("WINDWAKE_TEST_REAL_AUDIO") != "1":
        pytest.skip("set WINDWAKE_TEST_REAL_AUDIO=1 to exercise the real sound server in this session")
    import tempfile

    directory = Path(tempfile.mkdtemp(prefix="ww-audio-test-"))
    wav = directory / "sample.wav"
    recorder.start(wav)
    time.sleep(0.4)
    try:
        stopped = recorder.stop()
    except SpeechError:
        recorder.abort()
        pytest.skip("no audio source is available in this session")
        return
    assert stopped == wav and wav.is_file() and wav.stat().st_size > 44
    with wave.open(str(wav), "rb") as handle:
        assert handle.getnchannels() == 1
        assert handle.getframerate() == 16000
        assert handle.getsampwidth() == 2
    for child in directory.iterdir():
        child.unlink()
    directory.rmdir()
