"""Shared application controller for the Home window, compact bar and settings."""

from __future__ import annotations

import threading
import time
import uuid
from dataclasses import dataclass, field
from datetime import datetime
from typing import Any, Callable, Optional

from PySide6.QtCore import QObject, Qt, QTimer, Signal
from PySide6.QtGui import QGuiApplication

from ..core.engine import AgentLoop, TaskSnapshot
from ..core.intake import (
    CommandIntake,
    CommandLanguage,
    InputDecision,
    validate_answer,
    validate_typed_request,
)
from ..core.local_commands import local_action, parse_percentage
from ..core.policy import AgentPolicy, Approvals, apps_named, is_blocked, words
from ..core.providers import (
    LOCAL,
    ProviderError,
    ProviderManager,
    PROVIDERS,
    ConnectionResult,
    provider as provider_descriptor,
)
from ..core.sites import SiteBook, read_history_files
from ..core.speech import SpeechError, SpeechService
from ..core.storage import CatalogCache, Preferences, PreferencesStore
from ..core.types import InputBlocked, Problem, ScreenState
from ..platform import create_adapter, create_secret_store
from .hotkeys import HotkeyManager
from .theme import theme


@dataclass
class Activity:
    id: str
    request: str
    timestamp: datetime
    outcome: str = "running"  # running | done | stopped
    result: str = ""


class AppController(QObject):
    snapshotChanged = Signal(object)
    activityChanged = Signal()
    prefsChanged = Signal()
    providerChanged = Signal(str)
    catalogChanged = Signal(str)
    catalogBusy = Signal(str, bool)
    testChanged = Signal(str)
    tokensChanged = Signal()
    speechChanged = Signal()
    speechPreview = Signal(str)
    speechNotice = Signal(str)
    speechTestFinished = Signal(str, str)
    speechTestTick = Signal()
    observationStatusChanged = Signal(str)
    capabilitiesChanged = Signal()
    themeChanged = Signal()
    barToggleRequested = Signal()
    hotkeyStatusChanged = Signal()
    historyChanged = Signal()
    notice = Signal(str)

    # Internal thread -> UI signals
    _taskUpdate = Signal(object)
    _observationInternal = Signal(str)
    _catalogDone = Signal(str, str)
    _testDone = Signal(str, object)
    _speechFinished = Signal(int, str, str)
    _speechTestDone = Signal(str, str)
    _capabilitiesReady = Signal(object)
    _historyLoaded = Signal(object)

    def __init__(
        self,
        *,
        preferences_store: Optional[PreferencesStore] = None,
        secret_store: Any = None,
        adapter: Any = None,
        speech: Optional[SpeechService] = None,
        recorder_factory: Optional[Callable[[], Any]] = None,
        env: Optional[dict[str, str]] = None,
        enable_hotkeys: bool = True,
        start_background: bool = True,
        parent: Optional[QObject] = None,
    ) -> None:
        super().__init__(parent)
        import os

        self._env = env if env is not None else dict(os.environ)
        self.prefs_store = preferences_store or PreferencesStore()
        self.prefs: Preferences = self.prefs_store.load()
        self.secret_store = secret_store if secret_store is not None else create_secret_store()
        self.providers = ProviderManager(self.prefs.provider, secret_store=self.secret_store, cache=CatalogCache(), env=self._env)
        self.prefs.provider = self.providers.settings
        self.adapter = adapter if adapter is not None else create_adapter()
        self.adapter.on_status = self._on_observation_status
        self.engine = AgentLoop(self.adapter, on_update=self._on_task_update, approvals_provider=self._approvals)
        self.speech = speech or SpeechService(
            engine_path=self.prefs.speech_engine,
            model_path=self.prefs.speech_model,
            language=self.prefs.speech_language,
            recorder_factory=recorder_factory,
            env=self._env,
        )
        self.intake = CommandIntake()
        self.site_book = SiteBook()
        self._activity: list[Activity] = []
        self._installed_cache: Optional[list[str]] = None
        self._installed_lock = threading.Lock()
        self._history_thread: Optional[threading.Thread] = None
        self._history_last = 0.0

        self.session_tokens = 0
        self._last_engine_tokens = 0
        self._active_privacy_label = ""
        self._active_provider_id = ""
        self._observation_status = ""
        self._last_snapshot: TaskSnapshot = TaskSnapshot()
        self._capabilities: list[Any] = []
        self._capabilities_loading = False

        self._catalog_busy: set[str] = set()
        self._catalog_errors: dict[str, str] = {}
        self._test_busy: set[str] = set()
        self._test_results: dict[str, ConnectionResult] = {}

        self._listening = False
        self._transcribing = False
        self._test_recording = False
        self._test_transcribing = False
        self._speech_generation = 0
        self._utterance_counter = 0
        self._active_utterance = 0
        self._speech_cancel = threading.Event()
        self._pending_speech_text: Optional[str] = None
        self._speech_timer = QTimer(self)
        self._speech_timer.setInterval(150)
        self._speech_timer.timeout.connect(self._speech_tick)
        self._speech_auto_timer = QTimer(self)
        self._speech_auto_timer.setSingleShot(True)
        self._speech_auto_timer.setInterval(1200)
        self._speech_auto_timer.timeout.connect(self._commit_speech_preview)

        # Theme from preferences before any widget is built.
        theme().set(self.prefs.appearance, self.prefs.reduce_motion)

        self._taskUpdate.connect(self._handle_task_update)
        self._observationInternal.connect(self._handle_observation_status, Qt.ConnectionType.QueuedConnection)
        self._catalogDone.connect(self._handle_catalog_done, Qt.ConnectionType.QueuedConnection)
        self._testDone.connect(self._handle_test_done, Qt.ConnectionType.QueuedConnection)
        self._speechFinished.connect(self._handle_speech_finished, Qt.ConnectionType.QueuedConnection)
        self._speechTestDone.connect(self._handle_speech_test_done, Qt.ConnectionType.QueuedConnection)
        self._capabilitiesReady.connect(self._handle_capabilities_ready, Qt.ConnectionType.QueuedConnection)
        self._historyLoaded.connect(self._handle_history_loaded, Qt.ConnectionType.QueuedConnection)

        self.hotkey: Optional[HotkeyManager] = None
        if enable_hotkeys and self._env.get("WINDWAKE_DISABLE_HOTKEY") != "1":
            try:
                self.hotkey = HotkeyManager(self.adapter)
                self.hotkey.activated.connect(self._hotkey_activated)
                if self.prefs.hotkey_enabled:
                    self.hotkey.start()
            except Exception:
                self.hotkey = None

        if start_background:
            self._prefetch_apps()
            if self.prefs.uses_browser_history:
                self.refresh_history_async()
            self.refresh_capabilities_async()

    # --- Approvals / preferences -------------------------------------------
    def _approvals(self) -> Approvals:
        return Approvals(everyday=self.prefs.approvals_everyday, serious=self.prefs.approvals_serious)

    def approvals(self) -> Approvals:
        return self._approvals()

    def set_approvals(self, everyday: Optional[bool] = None, serious: Optional[bool] = None) -> None:
        if everyday is not None:
            self.prefs.approvals_everyday = bool(everyday)
            if self.prefs.approvals_everyday:
                self.prefs.approvals_serious = True
        if serious is not None and not self.prefs.approvals_everyday:
            self.prefs.approvals_serious = bool(serious)
        self._save_prefs()

    def _save_prefs(self) -> None:
        self.prefs.provider = self.providers.settings
        try:
            self.prefs_store.save(self.prefs)
        except OSError:
            pass
        self.prefsChanged.emit()

    def appearance(self) -> str:
        return self.prefs.appearance

    def set_appearance(self, mode: str) -> None:
        if mode not in ("dark", "light", "system"):
            mode = "dark"
        self.prefs.appearance = mode
        self._save_prefs()
        theme().set(mode, self.prefs.reduce_motion)
        self.themeChanged.emit()

    def cycle_appearance(self) -> None:
        order = ("dark", "light", "system")
        self.set_appearance(order[(order.index(self.prefs.appearance) + 1) % len(order)])

    def reduce_motion(self) -> bool:
        return self.prefs.reduce_motion

    def set_reduce_motion(self, enabled: bool) -> None:
        self.prefs.reduce_motion = bool(enabled)
        self._save_prefs()
        theme().set(self.prefs.appearance, self.prefs.reduce_motion)
        self.themeChanged.emit()

    def uses_browser_history(self) -> bool:
        return self.prefs.uses_browser_history

    def set_uses_browser_history(self, enabled: bool) -> None:
        enabled = bool(enabled)
        if self.prefs.uses_browser_history == enabled:
            return
        self.prefs.uses_browser_history = enabled
        self._save_prefs()
        if enabled:
            self.refresh_history_async(force=True)
        else:
            self.site_book = SiteBook()
            self.historyChanged.emit()
        self.refresh_capabilities_async()

    def remote_notice_acknowledged(self) -> bool:
        return self.prefs.remote_notice_ack

    def acknowledge_remote_notice(self) -> None:
        self.prefs.remote_notice_ack = True
        self._save_prefs()

    def reset_remote_notice(self) -> None:
        self.prefs.remote_notice_ack = False
        self._save_prefs()

    def hotkey_enabled(self) -> bool:
        return self.prefs.hotkey_enabled

    def set_hotkey_enabled(self, enabled: bool) -> None:
        self.prefs.hotkey_enabled = bool(enabled)
        self._save_prefs()
        if self.hotkey is not None:
            if enabled:
                self.hotkey.start()
            else:
                self.hotkey.stop()
        self.hotkeyStatusChanged.emit()

    def _hotkey_activated(self) -> None:
        self.barToggleRequested.emit()

    def hotkey_status_text(self) -> str:
        return self.hotkey.status_text() if self.hotkey is not None else "Shortcuts disabled"

    def hotkey_portal_available(self) -> bool:
        return bool(self.hotkey is not None and self.hotkey.portal_available())

    def bind_global_hotkey(self) -> bool:
        if self.hotkey is None:
            return False
        try:
            self.hotkey.bind_portal()
            self.hotkeyStatusChanged.emit()
            return True
        except Exception as exc:
            self.notice.emit(str(exc))
            self.hotkeyStatusChanged.emit()
            return False

    # --- Provider state ------------------------------------------------------
    def provider_id(self) -> str:
        return self.providers.provider_id

    def provider_descriptor(self, provider_id: Optional[str] = None):
        return provider_descriptor(provider_id or self.providers.provider_id)

    def set_provider(self, provider_id: str) -> None:
        try:
            self.providers.set_provider(provider_id)
        except ProviderError as exc:
            self.notice.emit(str(exc))
            return
        self._save_prefs()
        self.providerChanged.emit(provider_id)

    def provider_endpoint(self, provider_id: Optional[str] = None) -> str:
        return self.providers.current_endpoint(provider_id)

    def set_provider_endpoint(self, provider_id: str, url: str) -> None:
        self.providers.set_endpoint(provider_id, url)  # raises ProviderError for the dialog
        self._test_results.pop(provider_id, None)
        self._save_prefs()
        self.providerChanged.emit(provider_id)
        self.catalogChanged.emit(provider_id)

    def selected_model_id(self, provider_id: Optional[str] = None) -> str:
        return self.providers.selected_model_id(provider_id)

    def select_provider_model(self, provider_id: str, model_id: str) -> None:
        self.providers.select_model(provider_id, model_id)
        self._test_results.pop(provider_id, None)
        self._save_prefs()
        self.providerChanged.emit(provider_id)

    def provider_snapshot(self, provider_id: Optional[str] = None):
        return self.providers.snapshot(provider_id)

    def catalog_error(self, provider_id: Optional[str] = None) -> Optional[str]:
        pid = provider_id or self.providers.provider_id
        if pid in self._catalog_errors:
            return self._catalog_errors[pid]
        err = self.providers.last_catalog_error(pid)
        return err.message if err is not None else None

    def catalog_is_busy(self, provider_id: Optional[str] = None) -> bool:
        return (provider_id or self.providers.provider_id) in self._catalog_busy

    def missing_model_id(self, provider_id: Optional[str] = None) -> Optional[str]:
        return self.providers.missing_selected_model_id(provider_id)

    def key_status(self, provider_id: Optional[str] = None) -> str:
        return self.providers.key_status(provider_id or self.providers.provider_id)

    def key_for(self, provider_id: Optional[str] = None) -> str:
        return self.providers.key_for(provider_id or self.providers.provider_id)[0]

    def key_is_saved(self, provider_id: Optional[str] = None) -> bool:
        return self.providers.key_is_saved(provider_id or self.providers.provider_id)

    def set_session_key(self, provider_id: str, key: str) -> None:
        self.providers.set_session_key(provider_id, key)
        self._test_results.pop(provider_id, None)
        self.providerChanged.emit(provider_id)

    def save_provider_key(self, provider_id: str, key: str) -> bool:
        saved = self.providers.save_key(provider_id, key)
        self._test_results.pop(provider_id, None)
        self.providerChanged.emit(provider_id)
        return saved

    def remove_provider_key(self, provider_id: str) -> None:
        self.providers.remove_saved_key(provider_id)
        self._test_results.pop(provider_id, None)
        if self.engine.is_active and self._active_provider_id == provider_id:
            self.engine.stop("Account disconnected.")
        self.providerChanged.emit(provider_id)

    def keyring_available(self) -> bool:
        return bool(getattr(self.secret_store, "available", False))

    def keyring_backend_name(self) -> str:
        return str(getattr(self.secret_store, "backend_name", "Session memory"))

    def provider_summary(self) -> str:
        pid = self.providers.provider_id
        descriptor = provider_descriptor(pid)
        model = self.providers.selected_model_id(pid)
        if model:
            return f"{descriptor.name} · {model}"
        return f"{descriptor.name} · no model"

    def provider_is_configured(self, provider_id: Optional[str] = None) -> bool:
        pid = provider_id or self.providers.provider_id
        descriptor = provider_descriptor(pid)
        if not self.providers.selected_model_id(pid):
            return False
        if self.providers.missing_selected_model_id(pid):
            return False
        if descriptor.requires_key and not self.providers.has_credential(pid):
            return False
        try:
            self.providers.resolve_for_task(pid)
            return True
        except ProviderError:
            return False

    def refresh_catalog_async(self, provider_id: Optional[str] = None) -> None:
        pid = provider_id or self.providers.provider_id
        if pid in self._catalog_busy:
            return
        self._catalog_busy.add(pid)
        self._catalog_errors.pop(pid, None)
        self.catalogBusy.emit(pid, True)

        def work() -> None:
            error = ""
            try:
                self.providers.refresh_catalog(pid)
            except ProviderError as exc:
                error = exc.message
            except Exception as exc:
                error = f"Could not refresh models: {exc}"
            self._catalogDone.emit(pid, error)

        threading.Thread(target=work, name="windwake-catalog", daemon=True).start()

    def _handle_catalog_done(self, pid: str, error: str) -> None:
        self._catalog_busy.discard(pid)
        if error:
            self._catalog_errors[pid] = error
        self.catalogBusy.emit(pid, False)
        self.catalogChanged.emit(pid)

    def test_connection_async(self, provider_id: Optional[str] = None) -> None:
        pid = provider_id or self.providers.provider_id
        if pid in self._test_busy:
            return
        self._test_busy.add(pid)
        self.testChanged.emit(pid)

        def work() -> None:
            try:
                result = self.providers.test_connection(pid)
            except Exception as exc:
                result = ConnectionResult(False, f"Connection test failed: {exc}", "", 0, "error")
            self._testDone.emit(pid, result)

        threading.Thread(target=work, name="windwake-connection-test", daemon=True).start()

    def _handle_test_done(self, pid: str, result: ConnectionResult) -> None:
        self._test_busy.discard(pid)
        self._test_results[pid] = result
        if result.tokens > 0:
            self.session_tokens += result.tokens
            self.tokensChanged.emit()
        self.testChanged.emit(pid)

    def test_is_busy(self, provider_id: Optional[str] = None) -> bool:
        return (provider_id or self.providers.provider_id) in self._test_busy

    def test_result(self, provider_id: Optional[str] = None) -> Optional[ConnectionResult]:
        return self._test_results.get(provider_id or self.providers.provider_id)

    def tokens_session(self) -> int:
        return self.session_tokens

    # --- Capabilities / setup ------------------------------------------------
    def _collect_capabilities(self) -> list[Any]:
        caps = []
        try:
            caps.extend(self.adapter.capabilities())
        except Exception as exc:
            from ..platform.base import Capability

            caps.append(Capability("control", "Desktop observation & control", "unavailable", f"Could not check capabilities: {exc}"))
        from ..platform.base import Capability

        status = self.speech.status()
        if status["ready"]:
            caps.append(
                Capability(
                    id="speech",
                    title="Local speech transcription",
                    status="ready",
                    backend="whisper.cpp (local CLI)",
                    detail="Audio is recorded only while you listen, transcribed on this computer, then deleted. Raw audio is never sent to an AI provider.",
                )
            )
        else:
            caps.append(
                Capability(
                    id="speech",
                    title="Local speech transcription",
                    status="limited",
                    backend="whisper.cpp (local CLI)",
                    detail=status["detail"],
                    remediation="Install whisper.cpp (whisper-cli) and choose a ggml model file in Settings → Voice. Typing works without it.",
                )
            )
        if status["microphone_available"]:
            caps.append(
                Capability(
                    id="microphone",
                    title="Microphone capture",
                    status="ready",
                    backend=status["microphone"] or "Audio recorder",
                    detail="The microphone runs only while you explicitly start listening; there is no always-on wake phrase or background listening on desktop.",
                )
            )
        else:
            caps.append(
                Capability(
                    id="microphone",
                    title="Microphone capture",
                    status="unavailable",
                    backend="None found",
                    detail="No microphone capture tool/device was found.",
                    remediation="On Linux install pipewire-bin (pw-record) or alsa-utils (arecord). On Windows check that a recording device is enabled.",
                )
            )
        if self.keyring_available():
            caps.append(
                Capability(
                    id="keyring",
                    title="Key storage",
                    status="ready",
                    backend=self.keyring_backend_name(),
                    detail="Provider keys are saved only when you press Save and are never written to preferences files.",
                )
            )
        else:
            caps.append(
                Capability(
                    id="keyring",
                    title="Key storage",
                    status="limited",
                    backend=self.keyring_backend_name(),
                    detail="No system keyring is available. Provider keys stay in memory until Windwake quits and are never written to disk.",
                )
            )
        caps.append(
            Capability(
                id="history",
                title="Browser history matching",
                status="ready" if self.prefs.uses_browser_history else "limited",
                backend="Read-only SQLite",
                detail=(
                    f"Reads history files in place, read-only (mode=ro&immutable=1). {self.site_book.count} pages are indexed in memory; query strings never leave the file."
                    if self.prefs.uses_browser_history
                    else "Off. Matching browser history is disabled in General settings."
                ),
            )
        )
        return caps

    def refresh_capabilities_async(self) -> None:
        if self._capabilities_loading:
            return
        self._capabilities_loading = True

        def work() -> None:
            caps = self._collect_capabilities()
            self._capabilitiesReady.emit(caps)

        threading.Thread(target=work, name="windwake-capabilities", daemon=True).start()

    def refresh_capabilities_sync(self) -> list[Any]:
        caps = self._collect_capabilities()
        self._handle_capabilities_ready(caps)
        return caps

    def _handle_capabilities_ready(self, caps: list[Any]) -> None:
        self._capabilities_loading = False
        self._capabilities = list(caps)
        self.capabilitiesChanged.emit()

    def capabilities(self) -> list[Any]:
        return list(self._capabilities)

    def setup_items(self) -> list[dict[str, str]]:
        items: list[dict[str, str]] = []
        pid = self.providers.provider_id
        descriptor = provider_descriptor(pid)
        missing_model = not self.providers.selected_model_id(pid) or self.providers.missing_selected_model_id(pid)
        missing_key = descriptor.requires_key and not self.providers.has_credential(pid)
        if missing_key or missing_model:
            if missing_key:
                detail = "Needed for longer tasks. Add a local model (no key), or a cloud key; opening apps and known sites works without one."
            elif self.providers.missing_selected_model_id(pid):
                detail = f"The saved model “{self.providers.missing_selected_model_id(pid)}” is not in the loaded catalog. Choose another model or refresh the catalog."
            else:
                detail = "Choose a model for the selected provider. Local commands still work without an AI provider."
            items.append({"id": "ai", "title": "AI provider", "detail": detail, "button": "Set up"})
        control = next((cap for cap in self._capabilities if cap.id == "control"), None)
        if control is not None and control.status != "ready":
            detail = control.detail + (f" {control.remediation}" if control.remediation else "")
            items.append({"id": "permissions", "title": "Desktop control", "detail": detail, "button": "Review"})
        status = self.speech.status()
        if not status["ready"]:
            items.append({"id": "voice", "title": "Local speech", "detail": status["detail"], "button": "Voice settings"})
        elif not status["microphone_available"]:
            items.append(
                {
                    "id": "voice",
                    "title": "Microphone",
                    "detail": "Local transcription is ready, but no microphone capture tool was found.",
                    "button": "Voice settings",
                }
            )
        return items

    # --- Browser history -----------------------------------------------------
    def refresh_history_async(self, force: bool = False) -> None:
        if not self.prefs.uses_browser_history:
            return
        now = time.monotonic()
        if not force and now - self._history_last < 60:
            return
        if self._history_thread is not None and self._history_thread.is_alive():
            return
        self._history_last = now

        def work() -> None:
            try:
                sites = read_history_files(self.adapter.history_candidates())
                book = SiteBook(sites)
            except Exception:
                book = SiteBook()
            self._historyLoaded.emit(book)

        self._history_thread = threading.Thread(target=work, name="windwake-history", daemon=True)
        self._history_thread.start()

    def _handle_history_loaded(self, book: SiteBook) -> None:
        self.site_book = book
        self.historyChanged.emit()

    def indexed_site_count(self) -> int:
        return self.site_book.count

    # --- Apps ---------------------------------------------------------------
    def _prefetch_apps(self) -> None:
        def work() -> None:
            try:
                names = self.adapter.installed_apps()
            except Exception:
                names = []
            with self._installed_lock:
                if names:
                    self._installed_cache = names

        threading.Thread(target=work, name="windwake-apps", daemon=True).start()

    def installed_apps(self) -> list[str]:
        with self._installed_lock:
            if self._installed_cache is not None:
                return list(self._installed_cache)
        try:
            names = self.adapter.installed_apps()
        except Exception:
            names = []
        with self._installed_lock:
            self._installed_cache = names
        return list(names)

    # --- Task updates --------------------------------------------------------
    def _on_task_update(self, snapshot: TaskSnapshot) -> None:
        # Called from the engine thread or the UI thread.
        self._taskUpdate.emit(snapshot)

    def _handle_task_update(self, snap: TaskSnapshot) -> None:
        if snap.tokens != self._last_engine_tokens:
            delta = snap.tokens - self._last_engine_tokens
            if delta > 0:
                self.session_tokens += delta
                self.tokensChanged.emit()
            self._last_engine_tokens = snap.tokens
        if snap.state in ("finished", "stopped"):
            running = next((item for item in reversed(self._activity) if item.outcome == "running"), None)
            if running is not None:
                if snap.state == "finished":
                    running.outcome = "done"
                    running.result = snap.answer
                else:
                    running.outcome = "stopped"
                    running.result = snap.reason
                self.activityChanged.emit()
        if snap.state == "idle":
            self._active_provider_id = ""
            self._active_privacy_label = ""
            self._observation_status = ""
            self.observationStatusChanged.emit("")
        elif not snap.is_active:
            self._active_provider_id = ""
        self._last_snapshot = snap
        self.snapshotChanged.emit(snap)

    def _on_observation_status(self, text: str) -> None:
        self._observationInternal.emit(text or "")

    def _handle_observation_status(self, text: str) -> None:
        self._observation_status = text
        self.observationStatusChanged.emit(text)

    def snapshot(self) -> TaskSnapshot:
        return self._last_snapshot

    def privacy_label(self) -> str:
        return self._active_privacy_label

    def observation_status(self) -> str:
        return self._observation_status

    def activity(self) -> list[Activity]:
        return list(self._activity)

    def _append_activity(self, request: str) -> Activity:
        item = Activity(id=uuid.uuid4().hex, request=request, timestamp=datetime.now())
        self._activity.append(item)
        if len(self._activity) > 60:
            self._activity = self._activity[-60:]
        self.activityChanged.emit()
        return item

    def clear_activity(self) -> None:
        self._activity = [item for item in self._activity if item.outcome == "running"]
        self.activityChanged.emit()

    # --- Requests and task controls -----------------------------------------
    def submit_request(self, text: str) -> bool:
        self.cancel_pending_speech()
        try:
            raw = validate_typed_request(text)
        except InputBlocked as exc:
            self.notice.emit(str(exc))
            return False
        if self.engine.is_active:
            self.notice.emit("A task is running. Stop it first.")
            return False
        goal = CommandLanguage.normalize(raw)
        self._append_activity(goal)

        percentage = parse_percentage(goal)
        if percentage is not None:
            answer = f"{percentage.expression} = {percentage.result}."
            self._local_success(goal, f"Calculate {percentage.expression}", answer)
            return True

        installed = self.installed_apps()
        match = self.site_book.match(goal)
        opening = match.best
        sites = [match.best] if match.best is not None else list(match.close)

        # 1) A clear whole-request match in the user's own history opens locally.
        if match.best is not None and match.is_whole:
            site = match.best
            title = ScreenState.clean(site.title, 80) or site.address
            try:
                self.adapter.open_url(site.url)
            except Exception as exc:
                self._local_failure(goal, f"Open {title}", f"Could not open {site.address}: {exc}")
                return True
            self._local_success(goal, f"Open {title}", f"Opened {site.address} in your browser.")
            return True

        # 2) Local commands that need no model at all.
        action = local_action(goal, installed)
        if action is not None and action.kind == "open" and action.app:
            try:
                self.adapter.launch_app(action.app)
            except Exception as exc:
                self._local_failure(goal, f"Open {action.app}", str(exc))
                return True
            self._local_success(goal, f"Open {action.app}", f"Opened {action.app}.")
            return True
        if action is not None and action.kind == "search" and action.query and action.url:
            try:
                self.adapter.open_url(action.url)
            except Exception as exc:
                self._local_failure(goal, f"Search the web for “{action.query}”", f"Could not open the search: {exc}")
                return True
            self._local_success(
                goal,
                f"Search the web for “{action.query}”",
                f"Opened search results for “{action.query}” in your browser. Your browser sends the query to Google.",
            )
            return True

        # 3) Longer task: needs an explicitly selected local or cloud provider.
        try:
            brain = self.providers.brain_for_task()
        except ProviderError as exc:
            self._local_failure(goal, "Prepare the AI provider", str(exc))
            return True
        except Exception as exc:
            self._local_failure(goal, "Prepare the AI provider", f"Could not prepare the AI provider: {exc}")
            return True

        granted = list(apps_named(goal, installed))
        deictic = set(words(goal)) & {"this", "here", "current", "front", "active", "page", "window", "screen"}
        if deictic:
            try:
                front = self.adapter.front_app_name()  # type: ignore[attr-defined]
            except Exception:
                front = None
            if front and not is_blocked(front) and front not in granted:
                granted.append(front)
        selection = brain.selection
        self._active_provider_id = selection.provider_id
        if selection.kind == "local":
            self._active_privacy_label = f"Local model · {selection.model_id} · prompts stay on this computer"
        else:
            self._active_privacy_label = (
                f"Remote AI · {selection.provider_name} · only task text and allowed app controls are sent"
            )
        self._observation_status = ""
        try:
            self.engine.start(goal=goal, granted=granted, brain=brain, sites=sites, opening=opening)
        except Exception as exc:
            self._active_privacy_label = "No request sent"
            self._local_failure(goal, "Start task", str(exc))
            return True
        return True

    def _local_success(self, goal: str, label: str, answer: str) -> None:
        self._active_provider_id = ""
        self._active_privacy_label = "Local result · no AI provider contacted"
        self.engine.show_local_result(goal, label, answer, ok=True)

    def _local_failure(self, goal: str, label: str, message: str) -> None:
        self._active_provider_id = ""
        self._active_privacy_label = "No request sent"
        self.engine.show_local_result(goal, label, message, ok=False, detail=message)

    def run_again(self, request: str) -> None:
        if self.engine.is_active:
            return
        self.submit_request(request)

    def clear_task(self) -> None:
        self.cancel_pending_speech()
        self.engine.clear()
        self._active_provider_id = ""
        self._active_privacy_label = ""
        self._observation_status = ""
        self.observationStatusChanged.emit("")

    def stop_task(self, reason: str = "Stopped.") -> None:
        self.engine.stop(reason)

    def pause_task(self) -> None:
        self.engine.pause()

    def resume_task(self) -> None:
        self.engine.resume()

    def respond_approval(self, approved: bool) -> None:
        self.engine.respond(bool(approved))

    def answer_question(self, text: str) -> None:
        try:
            clean = validate_answer(text)
        except InputBlocked as exc:
            self.notice.emit(str(exc))
            return
        self.engine.answer(clean)

    # --- Speech --------------------------------------------------------------
    def speech_status(self) -> dict[str, Any]:
        status = self.speech.status()
        status.update(
            {
                "recording": self._listening or self._test_recording,
                "listening": self._listening,
                "transcribing": self._transcribing,
                "test_recording": self._test_recording,
                "test_transcribing": self._test_transcribing,
                "elapsed": self.speech.elapsed_seconds() if (self._listening or self._test_recording) else 0.0,
                "last_error": self.speech.last_error or "",
            }
        )
        return status

    def speech_label(self) -> str:
        status = self.speech.status()
        if status["ready"]:
            return status["model_name"] or "On-device"
        return "Not set up"

    def configure_speech(self, engine_path: str, model_path: str, language: str) -> None:
        self.prefs.speech_engine = engine_path.strip()
        self.prefs.speech_model = model_path.strip()
        self.prefs.speech_language = (language or "auto").strip() or "auto"
        self.speech.configure(self.prefs.speech_engine, self.prefs.speech_model, self.prefs.speech_language)
        self._save_prefs()
        self.speechChanged.emit()
        self.refresh_capabilities_async()

    def _speech_tick(self) -> None:
        elapsed = self.speech.elapsed_seconds()
        if elapsed >= self.speech.MAX_RECORDING_SECONDS:
            if self._listening:
                self.stop_listening()
            elif self._test_recording:
                self.stop_speech_test()
            return
        if self._test_recording:
            self.speechTestTick.emit()

    def start_listening(self) -> bool:
        if self._listening or self._transcribing:
            return False
        if self._test_recording or self._test_transcribing:
            self.notice.emit("Finish the microphone test in Settings first.")
            return False
        self.cancel_pending_speech()
        status = self.speech.status()
        if not status["ready"]:
            self.speechNotice.emit(status["detail"])
            return False
        try:
            self.speech.start_recording()
        except SpeechError as exc:
            self.speechNotice.emit(str(exc))
            return False
        self._speech_generation += 1
        self._utterance_counter += 1
        self._active_utterance = self._utterance_counter
        self._listening = True
        self._speech_timer.start()
        self.speechChanged.emit()
        return True

    def stop_listening(self) -> None:
        if not self._listening:
            return
        self._listening = False
        self._transcribing = True
        self._speech_timer.stop()
        self._speech_cancel = threading.Event()
        generation = self._speech_generation
        utterance = self._active_utterance
        cancel = self._speech_cancel
        self.speechChanged.emit()

        def work() -> None:
            try:
                text = self.speech.stop_recording_and_transcribe(cancel_event=cancel)
            except SpeechError as exc:
                self._speechFinished.emit(utterance, "", str(exc))
            except Exception as exc:
                self._speechFinished.emit(utterance, "", f"Transcription failed: {exc}")
            else:
                if generation == self._speech_generation:
                    self._speechFinished.emit(utterance, text, "")

        threading.Thread(target=work, name="windwake-speech", daemon=True).start()

    def toggle_listening(self) -> None:
        if self._listening:
            self.stop_listening()
        else:
            self.start_listening()

    def cancel_listening(self) -> None:
        if self._listening:
            self._listening = False
            self._transcribing = False
            self._speech_timer.stop()
            self._speech_generation += 1
            try:
                self.speech.cancel_recording()
            except Exception:
                pass
            self.speechChanged.emit()
        elif self._transcribing:
            self._speech_cancel.set()

    def _handle_speech_finished(self, utterance: int, text: str, error: str) -> None:
        self._transcribing = False
        self._speech_timer.stop()
        self.speechChanged.emit()
        if utterance != self._active_utterance:
            return
        if error:
            if "cancelled" not in error.lower():
                self.speechNotice.emit(error)
            return
        decision = self.intake.receive(text, f"utt-{utterance}", is_final=True, busy=self.engine.is_active)
        if decision.kind == "ignore":
            return
        if decision.kind == "blocked":
            self.speechNotice.emit(decision.reason or "That spoken request was blocked.")
            return
        if decision.kind == "stop":
            if self.engine.is_active:
                self.engine.stop("Stopped by voice.")
            else:
                self.cancel_pending_speech()
                self.speechPreview.emit("")
            return
        if decision.kind == "preview" and decision.text:
            self.cancel_pending_speech()
            self._pending_speech_text = decision.text
            self.speechPreview.emit(decision.text)
            self._speech_auto_timer.start()

    def _commit_speech_preview(self) -> None:
        text = self._pending_speech_text
        self._pending_speech_text = None
        if not text:
            return
        self.speechPreview.emit("")
        self.submit_request(text)

    def cancel_pending_speech(self) -> None:
        self._speech_auto_timer.stop()
        self._pending_speech_text = None

    def has_pending_speech_preview(self) -> bool:
        return self._pending_speech_text is not None

    def speech_elapsed(self) -> float:
        return self.speech.elapsed_seconds()

    def start_speech_test(self) -> bool:
        if self._test_recording or self._test_transcribing:
            return False
        if self._listening or self._transcribing:
            self.notice.emit("Stop the main microphone first.")
            return False
        status = self.speech.status()
        if not status["ready"]:
            self.speechNotice.emit(status["detail"])
            return False
        try:
            self.speech.start_recording()
        except SpeechError as exc:
            self.speechTestFinished.emit("", str(exc))
            return False
        self._test_recording = True
        self._speech_timer.start()
        self.speechChanged.emit()
        return True

    def stop_speech_test(self) -> None:
        if not self._test_recording:
            return
        self._test_recording = False
        self._test_transcribing = True
        self._speech_timer.stop()
        self._test_cancel = threading.Event()
        self.speechChanged.emit()

        def work() -> None:
            try:
                text = self.speech.stop_recording_and_transcribe(cancel_event=self._test_cancel)
            except SpeechError as exc:
                self._speechTestDone.emit("", str(exc))
            except Exception as exc:
                self._speechTestDone.emit("", f"Transcription failed: {exc}")
            else:
                self._speechTestDone.emit(text, "")

        threading.Thread(target=work, name="windwake-speech-test", daemon=True).start()

    def cancel_speech_test(self) -> None:
        if self._test_recording:
            self._test_recording = False
            self._speech_timer.stop()
            try:
                self.speech.cancel_recording()
            except Exception:
                pass
            self.speechChanged.emit()
        elif self._test_transcribing:
            getattr(self, "_test_cancel", threading.Event()).set()

    def _handle_speech_test_done(self, text: str, error: str) -> None:
        self._test_transcribing = False
        self._speech_timer.stop()
        self.speechChanged.emit()
        self.speechTestFinished.emit(text, error)

    # --- Lifecycle -----------------------------------------------------------
    def shutdown(self) -> None:
        self.cancel_pending_speech()
        if self._listening or self._test_recording:
            try:
                self.speech.cancel_recording()
            except Exception:
                pass
        elif self._transcribing or self._test_transcribing:
            self._speech_cancel.set()
        try:
            if self.hotkey is not None:
                self.hotkey.stop()
        except Exception:
            pass
        try:
            if self.engine.is_active:
                self.engine.stop("Windwake is closing.")
        except Exception:
            pass
        try:
            self.adapter.shutdown()
        except Exception:
            pass
        self._save_prefs()
