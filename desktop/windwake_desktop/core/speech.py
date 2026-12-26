"""Local speech-to-text using an external whisper.cpp CLI.

No audio leaves this computer. Microphone capture only runs while explicitly
started, writes a private temporary WAV, and deletes it after transcription.
No model weights are bundled or downloaded automatically.
"""

from __future__ import annotations

import os
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from pathlib import Path
from typing import Any, Callable, Optional

from .privacy import redact, sanitized_excerpt
from .storage import app_data_dir
from .types import Problem


class SpeechError(Problem):
    pass


_SECRET_ENV_FRAGMENTS = ("API_KEY", "TOKEN", "SECRET", "PASSWORD", "CREDENTIAL", "AUTHORIZATION", "COOKIE")


def sanitized_subprocess_env(extra: Optional[dict[str, str]] = None) -> dict[str, str]:
    """Copy the environment without cloud credentials for local helper tools."""
    env: dict[str, str] = {}
    for key, value in os.environ.items():
        upper = key.upper()
        if any(fragment in upper for fragment in _SECRET_ENV_FRAGMENTS):
            continue
        env[key] = value
    if extra:
        env.update(extra)
    return env


def _is_executable_file(path: Path) -> bool:
    try:
        if not path.is_file():
            return False
        if sys.platform == "win32":
            return path.suffix.lower() in (".exe", ".com", ".bat", ".cmd")
        return os.access(path, os.X_OK)
    except OSError:
        return False


def find_engine(configured: str = "", env: Optional[dict[str, str]] = None) -> Optional[str]:
    env = env if env is not None else dict(os.environ)
    candidates: list[str] = []
    env_engine = (env.get("WINDWAKE_SPEECH_ENGINE") or "").strip()
    if env_engine:
        candidates.append(env_engine)
    if configured.strip():
        candidates.append(configured.strip())
    for name in ("whisper-cli", "whisper-cli.exe"):
        found = shutil.which(name, path=env.get("PATH"))
        if found:
            candidates.append(found)
    for raw in candidates:
        path = Path(raw).expanduser()
        if _is_executable_file(path):
            return str(path)
    return None


def find_model(configured: str = "", env: Optional[dict[str, str]] = None) -> Optional[str]:
    env = env if env is not None else dict(os.environ)
    env_model = (env.get("WINDWAKE_SPEECH_MODEL") or "").strip()
    if env_model:
        path = Path(env_model).expanduser()
        if path.is_file():
            return str(path)
    if configured.strip():
        path = Path(configured.strip()).expanduser()
        if path.is_file():
            return str(path)
    # Convenience: a single ggml/whisper .bin model kept in Windwake's data folder.
    models_dir = app_data_dir() / "models"
    try:
        bins = sorted(p for p in models_dir.glob("*.bin") if p.is_file())
        if len(bins) == 1:
            return str(bins[0])
    except OSError:
        pass
    return None


class SpeechService:
    """Finds local engine/model, records on demand, transcribes locally."""

    MAX_RECORDING_SECONDS = 30.0

    def __init__(
        self,
        engine_path: str = "",
        model_path: str = "",
        language: str = "auto",
        recorder_factory: Optional[Callable[[], Any]] = None,
        env: Optional[dict[str, str]] = None,
    ) -> None:
        self._configured_engine = engine_path
        self._configured_model = model_path
        self.language = (language or "auto").strip() or "auto"
        self._recorder_factory = recorder_factory
        self._env = env if env is not None else dict(os.environ)
        self._lock = threading.RLock()
        self._active_recorder: Any = None
        self._active_path: Optional[Path] = None
        self._active_dir: Optional[Path] = None
        self._started_at: Optional[float] = None
        self._recording = False
        self._transcribing = False
        self._last_error: Optional[str] = None

    # Configuration and capabilities ----------------------------------------
    def configure(self, engine_path: str = "", model_path: str = "", language: str = "auto") -> None:
        with self._lock:
            self._configured_engine = engine_path or ""
            self._configured_model = model_path or ""
            self.language = (language or "auto").strip() or "auto"

    @property
    def configured_engine(self) -> str:
        return self._configured_engine

    @property
    def configured_model(self) -> str:
        return self._configured_model

    @property
    def engine_path(self) -> Optional[str]:
        return find_engine(self._configured_engine, self._env)

    @property
    def model_path(self) -> Optional[str]:
        return find_model(self._configured_model, self._env)

    @property
    def engine_ready(self) -> bool:
        return self.engine_path is not None

    @property
    def model_ready(self) -> bool:
        return self.model_path is not None

    @property
    def is_ready(self) -> bool:
        return self.engine_ready and self.model_ready

    @property
    def is_recording(self) -> bool:
        with self._lock:
            return self._recording

    @property
    def is_transcribing(self) -> bool:
        with self._lock:
            return self._transcribing

    @property
    def last_error(self) -> Optional[str]:
        return self._last_error

    @property
    def model_name(self) -> str:
        model = self.model_path
        return Path(model).name if model else ""

    def status(self) -> dict[str, Any]:
        engine = self.engine_path
        model = self.model_path
        recorder = self._make_recorder_safe()
        microphone = bool(recorder is not None and getattr(recorder, "available", False))
        audio_description = getattr(recorder, "description", "") if recorder is not None else ""
        if engine and model:
            state = "ready"
            detail = "Local transcription is ready. Audio stays on this computer."
        elif engine and not model:
            state = "needs_model"
            detail = "A whisper.cpp engine was found. Choose a ggml model file in Settings → Voice."
        elif model and not engine:
            state = "needs_engine"
            detail = "A model file was found. Install whisper.cpp or choose the whisper-cli executable."
        else:
            state = "needs_setup"
            detail = "Local speech is not set up. Install whisper.cpp and choose a model; typing works without it."
        return {
            "state": state,
            "detail": detail,
            "engine_path": engine or "",
            "engine_found": bool(engine),
            "model_path": model or "",
            "model_found": bool(model),
            "ready": bool(engine and model),
            "microphone_available": microphone,
            "microphone": audio_description,
            "language": self.language,
            "model_name": Path(model).name if model else "",
        }

    def _make_recorder_safe(self) -> Any:
        try:
            return self._make_recorder()
        except Exception:
            return None

    def _make_recorder(self) -> Any:
        if self._recorder_factory is not None:
            return self._recorder_factory()
        from ..platform.audio import create_recorder

        return create_recorder()

    # Recording --------------------------------------------------------------
    def start_recording(self) -> None:
        if not self.is_ready:
            raise SpeechError(self.status()["detail"])
        with self._lock:
            if self._recording:
                return
            self._last_error = None
            recorder = self._make_recorder()
            if not getattr(recorder, "available", False):
                raise SpeechError("No microphone capture tool is available. Install PipeWire (pw-record) or ALSA (arecord).")
            directory = Path(tempfile.mkdtemp(prefix="windwake-speech-"))
            try:
                os.chmod(directory, 0o700)
            except OSError:
                pass
            wav_path = directory / f"speech-{uuid.uuid4().hex}.wav"
            try:
                recorder.start(wav_path)
            except Exception as exc:
                self._cleanup_dir(directory)
                raise SpeechError(f"Could not start the microphone: {exc}") from exc
            self._active_recorder = recorder
            self._active_path = wav_path
            self._active_dir = directory
            self._started_at = time.monotonic()
            self._recording = True

    def elapsed_seconds(self) -> float:
        with self._lock:
            if self._started_at is None:
                return 0.0
            return max(0.0, time.monotonic() - self._started_at)

    def cancel_recording(self) -> None:
        with self._lock:
            recorder = self._active_recorder
            directory = self._active_dir
            self._active_recorder = None
            self._active_path = None
            self._active_dir = None
            self._started_at = None
            self._recording = False
        if recorder is not None:
            try:
                recorder.abort()
            except Exception:
                pass
        if directory is not None:
            self._cleanup_dir(directory)

    def stop_recording_and_transcribe(self, cancel_event: Any = None) -> str:
        with self._lock:
            if not self._recording or self._active_recorder is None:
                raise SpeechError("The microphone is not recording.")
            self._recording = False
            recorder = self._active_recorder
            wav_path = self._active_path
            directory = self._active_dir
            self._active_recorder = None
            self._active_path = None
            self._active_dir = None
            self._started_at = None
            self._transcribing = True
        try:
            try:
                recorded = recorder.stop()
            except Exception as exc:
                self._last_error = str(exc)
                raise SpeechError(f"Recording failed: {exc}") from exc
            if recorded is not None:
                wav_path = Path(recorded)
            if wav_path is None or directory is None:
                raise SpeechError("No audio was captured.")
            return self._transcribe_in_directory(wav_path, directory, cancel_event)
        finally:
            with self._lock:
                self._transcribing = False
            if directory is not None:
                self._cleanup_dir(directory)

    @staticmethod
    def _cleanup_dir(directory: Path) -> None:
        try:
            for child in directory.iterdir():
                try:
                    child.unlink()
                except OSError:
                    pass
            directory.rmdir()
        except OSError:
            pass

    def _transcribe_in_directory(self, wav_path: Path, directory: Path, cancel_event: Any = None) -> str:
        try:
            return self.transcribe_file(wav_path, cancel_event=cancel_event, cleanup_dir=directory)
        except SpeechError as exc:
            self._last_error = str(exc)
            raise
        finally:
            # The temporary WAV never outlives the transcription call.
            try:
                wav_path.unlink()
            except OSError:
                pass

    # Transcription ----------------------------------------------------------
    def transcribe_file(self, wav_path: Path, cancel_event: Any = None, cleanup_dir: Optional[Path] = None) -> str:
        engine = self.engine_path
        model = self.model_path
        if not engine:
            raise SpeechError("A local whisper.cpp engine (whisper-cli) is not configured. Set it in Settings → Voice.")
        if not model:
            raise SpeechError("A local whisper model file is not configured. Set it in Settings → Voice.")
        try:
            if not wav_path.is_file() or wav_path.stat().st_size <= 44:
                raise SpeechError("No audio was captured. Check the microphone and try again.")
        except OSError as exc:
            raise SpeechError("No audio was captured. Check the microphone and try again.") from exc
        if cancel_event is not None and cancel_event.is_set():
            raise SpeechError("Transcription cancelled.")

        work_dir = Path(tempfile.mkdtemp(prefix="windwake-whisper-", dir=str(cleanup_dir) if cleanup_dir else None))
        try:
            os.chmod(work_dir, 0o700)
        except OSError:
            pass
        prefix = work_dir / "transcript"
        language = self.language or "auto"
        argv = [
            engine,
            "-m",
            model,
            "-f",
            str(wav_path),
            "-otxt",
            "-of",
            str(prefix),
            "-l",
            language,
            "-nt",
        ]
        env = sanitized_subprocess_env()
        creationflags = 0
        if sys.platform == "win32":
            creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
        stdout_path = work_dir / "stdout.log"
        stderr_path = work_dir / "stderr.log"
        try:
            stdout_f = open(stdout_path, "wb")
            stderr_f = open(stderr_path, "wb")
            try:
                proc = subprocess.Popen(
                    argv,
                    stdin=subprocess.DEVNULL,
                    stdout=stdout_f,
                    stderr=stderr_f,
                    env=env,
                    cwd=str(work_dir),
                    shell=False,
                    start_new_session=(sys.platform != "win32"),
                    creationflags=creationflags,
                )
            finally:
                stdout_f.close()
                stderr_f.close()
        except OSError as exc:
            self._cleanup_dir(work_dir)
            raise SpeechError(f"Could not run the local transcription engine: {exc}") from exc

        started = time.monotonic()
        timeout = 120.0
        try:
            while True:
                if cancel_event is not None and cancel_event.is_set():
                    self._terminate(proc)
                    raise SpeechError("Transcription cancelled.")
                code = proc.poll()
                if code is not None:
                    break
                if time.monotonic() - started > timeout:
                    self._terminate(proc)
                    raise SpeechError("Local transcription took too long and was stopped.")
                time.sleep(0.05)
        finally:
            if proc.poll() is None:
                self._terminate(proc)

        try:
            stdout_b = stdout_path.read_bytes()[:65536] if stdout_path.is_file() else b""
            stderr_b = stderr_path.read_bytes()[:65536] if stderr_path.is_file() else b""
            if proc.returncode != 0:
                excerpt = sanitized_excerpt(stderr_b or stdout_b or b"", 240)
                raise SpeechError("Local transcription failed." + (f" {excerpt}" if excerpt else ""))
            txt_path = prefix.with_suffix(".txt")
            text = ""
            if txt_path.is_file():
                try:
                    text = txt_path.read_text(encoding="utf-8", errors="replace")
                except OSError:
                    text = ""
            if not text.strip() and stdout_b:
                text = stdout_b.decode("utf-8", errors="replace")
            cleaned = " ".join(text.split())
            if len(cleaned) > 2000:
                cleaned = cleaned[:2000]
            if not cleaned:
                raise SpeechError("The local transcription engine returned no text. Try speaking again.")
            return cleaned
        finally:
            self._cleanup_dir(work_dir)

    @staticmethod
    def _terminate(proc: subprocess.Popen) -> None:
        try:
            if sys.platform != "win32":
                os.killpg(proc.pid, signal.SIGTERM)
            else:
                proc.terminate()
            proc.wait(timeout=1.5)
        except Exception:
            try:
                proc.kill()
                proc.wait(timeout=1.0)
            except Exception:
                pass
