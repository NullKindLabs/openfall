import threading
import time
from typing import Callable, Optional

from windwake_desktop.core.engine import AgentLoop, TaskSnapshot
from windwake_desktop.core.types import AgentStep, Problem, ScreenControl, ScreenState


def wait_until(predicate: Callable[[], bool], timeout: float = 4.0, interval: float = 0.01) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return True
        time.sleep(interval)
    return predicate()


class Collector:
    def __init__(self) -> None:
        self.snapshots: list[TaskSnapshot] = []
        self._lock = threading.Lock()

    def __call__(self, snapshot: TaskSnapshot) -> None:
        with self._lock:
            self.snapshots.append(snapshot)

    @property
    def latest(self) -> Optional[TaskSnapshot]:
        with self._lock:
            return self.snapshots[-1] if self.snapshots else None


class ScriptedWorld:
    def __init__(self, screens=None, apps=None):
        self.screens = list(screens or [ScreenState(app="Calculator", window="Calculator", lines=(ScreenControl(1, "button", "1"),))])
        self.apps = list(apps or ["Calculator", "Notes", "TextEdit", "Firefox", "Files"])
        self.performed: list[tuple[AgentStep, ScreenState]] = []
        self.perform_error: Optional[Exception] = None
        self.on_perform = None
        self.observe_count = 0

    def resolve_app(self, name):
        for app in self.apps:
            if app.lower() == name.lower():
                return app
        return None

    def observe(self):
        self.observe_count += 1
        index = min(self.observe_count - 1, len(self.screens) - 1)
        return self.screens[index]

    def perform(self, step, screen):
        self.performed.append((step, screen))
        if self.on_perform:
            self.on_perform(step, screen, self)
        if self.perform_error:
            raise self.perform_error


class ScriptedBrain:
    def __init__(self, replies):
        self.replies = list(replies)
        self.prompts: list[tuple[str, str]] = []
        self.calls = 0
        self.on_reply = None

    def reply(self, system, user, cancel_event=None):
        self.prompts.append((system, user))
        self.calls += 1
        if self.on_reply:
            result = self.on_reply(self.calls, cancel_event)
            if result is not None:
                return result
        if not self.replies:
            return '{"do":"answer","text":"done"}', 1
        item = self.replies.pop(0)
        if callable(item):
            item = item(cancel_event)
        if isinstance(item, Exception):
            raise item
        if isinstance(item, str):
            return item, 3
        return item


def wait_state(loop: AgentLoop, states, timeout: float = 4.0) -> TaskSnapshot:
    if isinstance(states, str):
        states = (states,)
    ok = wait_until(lambda: loop.snapshot().state in states, timeout=timeout)
    assert ok, f"timed out waiting for {states}; latest={loop.snapshot()}"
    return loop.snapshot()


class StubAdapter:
    """In-memory DESKTOP adapter used by controller/UI tests (never OS calls)."""

    def __init__(self, apps=None, screens=None):
        self.apps = list(apps if apps is not None else ["Calculator", "Files", "Firefox"])
        self.screens = list(screens or [])
        self.launched: list[str] = []
        self.opened_urls: list[str] = []
        self.performed: list[AgentStep] = []
        self.on_status = None
        self.launch_error = None
        self.open_error = None
        self.caps = None
        self.platform_key = "stub"
        self.display_name = "Stub"
        self.observe_calls = 0
        self.success_after_perform = True

    def installed_apps(self):
        return list(self.apps)

    def refresh_installed_apps(self):
        pass

    def resolve_app(self, name):
        from windwake_desktop.core.policy import resolve_app

        return resolve_app(name, self.apps)

    def history_candidates(self):
        return []

    def observe(self):
        self.observe_calls += 1
        if self.screens:
            return self.screens[min(self.observe_calls - 1, len(self.screens) - 1)]
        return ScreenState(app="Desktop", window="", lines=("(no app window is open for this task yet; open the app you need)",))

    def perform(self, step, screen):
        self.performed.append(step)
        if self.on_status:
            self.on_status("Reading the front window")
        if self.screens:
            # Advance to the next scripted screen after each action.
            self._screen_index = getattr(self, "_screen_index", 0) + 1
            self.observe_calls = min(self._screen_index, len(self.screens) - 1)

    def launch_app(self, name):
        if self.launch_error:
            raise self.launch_error
        self.launched.append(name)

    def open_url(self, url):
        if self.open_error:
            raise self.open_error
        self.opened_urls.append(url)

    def front_app_name(self):
        return None

    def capabilities(self):
        from windwake_desktop.platform.base import Capability

        if self.caps is not None:
            return list(self.caps)
        return [
            Capability("control", "Desktop observation & control", "ready", "Stub adapter ready.", backend="Stub"),
            Capability("input", "Keyboard & pointer input", "ready", "Stub input ready.", backend="Stub"),
            Capability("observation", "Screen observation scope", "ready", "Accessibility only; no screenshots or background collection.", backend="Accessibility tree only"),
            Capability("hotkey", "Global hotkey", "ready", "Stub hotkey.", backend="Stub"),
        ]

    def shutdown(self):
        pass


class StubRecorder:
    available = True
    description = "Stub microphone"

    def start(self, path):
        self.path = path
        path.write_bytes(b"RIFF" + b"\x00" * 40 + b"\x00" * 160)

    def stop(self):
        return self.path

    def abort(self):
        try:
            self.path.unlink()
        except Exception:
            pass


class FakeSpeech:
    """SpeechService-compatible stub that returns scripted transcripts (no audio/subprocess)."""

    MAX_RECORDING_SECONDS = 30.0

    def __init__(self, ready=True, next_transcript="open calculator"):
        self.ready = ready
        self.next_transcript = next_transcript
        self.next_error = None
        self.engine_path = "/fake/whisper-cli" if ready else ""
        self.model_path = "/fake/ggml.bin" if ready else ""
        self.language = "en"
        self.last_error = ""
        self.configured = (self.engine_path, self.model_path, self.language)
        self.recording = False
        self.transcribing = False
        self.started_count = 0
        self.cancelled_count = 0

    def configure(self, engine_path="", model_path="", language="auto"):
        self.configured = (engine_path, model_path, language)
        self.engine_path = engine_path
        self.model_path = model_path
        self.language = language
        self.ready = bool(engine_path.strip() and model_path.strip())

    @property
    def is_recording(self):
        return self.recording

    @property
    def is_transcribing(self):
        return self.transcribing

    @property
    def configured_engine(self):
        return self.engine_path

    @property
    def configured_model(self):
        return self.model_path

    @property
    def is_ready(self):
        return self.ready

    @property
    def engine_ready(self):
        return bool(self.engine_path)

    @property
    def model_ready(self):
        return bool(self.model_path)

    def status(self):
        if self.ready:
            return {
                "state": "ready",
                "detail": "Local transcription is ready. Audio stays on this computer.",
                "engine_path": self.engine_path,
                "engine_found": True,
                "model_path": self.model_path,
                "model_found": True,
                "ready": True,
                "microphone_available": True,
                "microphone": "Stub microphone",
                "language": self.language,
                "model_name": "ggml-fake.bin",
            }
        return {
            "state": "needs_setup",
            "detail": "Local speech is not set up. Install whisper.cpp and choose a model; typing works without it.",
            "engine_path": self.engine_path,
            "engine_found": False,
            "model_path": self.model_path,
            "model_found": False,
            "ready": False,
            "microphone_available": True,
            "microphone": "Stub microphone",
            "language": self.language,
            "model_name": "",
        }

    def start_recording(self):
        if not self.ready:
            from windwake_desktop.core.speech import SpeechError

            raise SpeechError(self.status()["detail"])
        self.started_count += 1
        self.recording = True

    def elapsed_seconds(self):
        return 0.4 if self.recording else 0.0

    def stop_recording_and_transcribe(self, cancel_event=None):
        self.recording = False
        self.transcribing = True
        try:
            if cancel_event is not None and getattr(cancel_event, "is_set", lambda: False)():
                from windwake_desktop.core.speech import SpeechError

                raise SpeechError("Transcription cancelled.")
            if self.next_error:
                from windwake_desktop.core.speech import SpeechError

                raise SpeechError(self.next_error)
            return self.next_transcript
        finally:
            self.transcribing = False

    def cancel_recording(self):
        self.recording = False
        self.cancelled_count += 1


def pump_until(app, predicate, timeout=4.0, interval=0.01):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        app.processEvents()
        if predicate():
            return True
        time.sleep(interval)
    app.processEvents()
    return predicate()
