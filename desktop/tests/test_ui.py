import os
import pathlib
import time

import pytest

from PySide6.QtCore import Qt
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QLabel, QListWidget, QPushButton

pytest.importorskip("PySide6")

from windwake_desktop.core.engine import TaskSnapshot
from windwake_desktop.core.providers import LOCAL, OPENAI_COMPATIBLE, ProviderSettings
from windwake_desktop.core.storage import MemorySecretStore, PreferencesStore
from windwake_desktop.core.task_phase import ApprovalDetails, TaskPhase
from windwake_desktop.core.types import ControlKind, ScreenControl, ScreenState
from windwake_desktop.ui.controller import AppController
from windwake_desktop.ui.home_window import HomeWindow
from windwake_desktop.ui.quick_bar import QuickBarWindow
from windwake_desktop.ui.settings_dialog import SettingsDialog
from windwake_desktop.ui.theme import theme
from wwtest_helpers import (
    Collector,
    FakeSpeech,
    ScriptedBrain,
    ScriptedWorld,
    StubAdapter,
    StubRecorder,
    pump_until,
    wait_until,
)


@pytest.fixture(scope="module")
def qt_app():
    os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
    from windwake_desktop.ui.app import create_application

    app = create_application(["windwake-ui-tests"])
    app.setQuitOnLastWindowClosed(False)
    yield app


def make_controller(tmp_path, monkeypatch, *, adapter=None, speech=None):
    monkeypatch.setenv("WINDWAKE_HOME", str(tmp_path / "home"))
    prefs = PreferencesStore(tmp_path / "prefs.json")
    controller = AppController(
        preferences_store=prefs,
        secret_store=MemorySecretStore(),
        adapter=adapter or StubAdapter(),
        speech=speech,
        env={},
        enable_hotkeys=False,
        start_background=False,
    )
    return controller


def find_button(root, text):
    for button in root.findChildren(QPushButton):
        if button.text().strip() == text:
            return button
    raise AssertionError(f"button {text!r} not found; have: {[b.text() for b in root.findChildren(QPushButton)]}")


def test_home_renders_airflow_ui_and_theme_switching(qt_app, tmp_path, monkeypatch):
    adapter = StubAdapter()
    controller = make_controller(tmp_path, monkeypatch, adapter=adapter)
    try:
        controller.refresh_capabilities_sync()
        home = HomeWindow(controller)
        home.resize(760, 840)
        home.show()
        qt_app.processEvents()
        assert home.windowTitle() == "Windwake"
        assert not home.windowIcon().isNull()
        # Prompt overlay placeholder is visible until text is typed.
        assert home._prompt._placeholder.isVisible()
        assert home._prompt._placeholder.text() == "What should I do?"
        assert home._prompt.height() >= 50
        assert home._stack.currentIndex() == 0
        # Dark Airflow is the default.
        assert theme().is_dark is True
        assert lookup(theme().palette.falls) == "#67B9FF"
        # Remote notice banner with Got it button.
        assert not controller.remote_notice_acknowledged()
        find_button(home, "Got it").click()
        qt_app.processEvents()
        assert controller.remote_notice_acknowledged()
        prefs_loaded = PreferencesStore(tmp_path / "prefs.json").load()
        assert prefs_loaded.remote_notice_ack is True
        # Setup tells the truth about what is missing.
        assert "AI provider" in [lbl.text() for lbl in home.findChildren(QLabel)]
        # Typing switches phase to Drafting and enables Run task.
        QTest.keyClicks(home._prompt, "open calc")
        qt_app.processEvents()
        assert home._run_button.isVisible() and home._cancel_button.isVisible()
        assert home._prompt._placeholder.isVisible() is False
        assert home._header_badge._label.text() == "Drafting"
        # Appearance cycles Dark -> Light -> System -> Dark.
        home._appearance_button.click()
        qt_app.processEvents()
        assert controller.appearance() == "light" and theme().is_dark is False
        assert lookup(theme().palette.ink) == "#142C4A"
        home._appearance_button.click()
        qt_app.processEvents()
        assert controller.appearance() == "system"
        home._appearance_button.click()
        qt_app.processEvents()
        assert controller.appearance() == "dark" and theme().is_dark is True
        # Drawer toggle hides and shows setup/history.
        assert home._drawer_scroll.isVisible()
        home._drawer_button.click()
        qt_app.processEvents()
        assert not home._drawer_scroll.isVisible()
        home._drawer_button.click()
        qt_app.processEvents()
        assert home._drawer_scroll.isVisible()
        # Ringing the whole UI at both themes must not raise.
        assert not home.grab().isNull()
        controller.set_appearance("light")
        qt_app.processEvents()
        assert not home.grab().isNull()
        home.close()
    finally:
        controller.shutdown()


def lookup(color: str) -> str:
    return color.upper()


def test_local_commands_and_history_through_home(qt_app, tmp_path, monkeypatch):
    adapter = StubAdapter(apps=["Calculator", "Files", "Terminal"])
    controller = make_controller(tmp_path, monkeypatch, adapter=adapter)
    try:
        controller.refresh_capabilities_sync()
        home = HomeWindow(controller)
        home.resize(760, 840)
        home.show()
        qt_app.processEvents()
        # Percentage is instant and local.
        QTest.keyClicks(home._prompt, "What is 15% of 8500?")
        QTest.keyClick(home._prompt, Qt.Key.Key_Return)
        qt_app.processEvents()
        snap = controller.snapshot()
        assert snap.state == "finished"
        assert snap.answer == "15% of 8500 = 1275."
        assert home._stack.currentIndex() == 1
        assert home._card._answer_label.isVisible()
        assert "1275" in home._card._answer_label.text()
        assert controller.privacy_label().startswith("Local result")
        assert controller.activity()[-1].outcome == "done"
        # New request returns to the prompt.
        find_button(home._card, "New request").click()
        qt_app.processEvents()
        assert controller.snapshot().state == "idle"
        assert home._stack.currentIndex() == 0
        # Open app is local, no model needed.
        QTest.keyClicks(home._prompt, "Open Calculator")
        QTest.keyClick(home._prompt, Qt.Key.Key_Return)
        qt_app.processEvents()
        assert adapter.launched == ["Calculator"]
        assert controller.snapshot().state == "finished"
        assert "Opened Calculator" in controller.snapshot().answer
        # History shows both finished activities; run again launches a new activity.
        rows = [lbl.text() for lbl in home.findChildren(QLabel)]
        assert any("This session" in text for text in rows)
        find_button(home._card, "New request").click()
        qt_app.processEvents()
        activity_before = len(controller.activity())
        home._run_again("Open Calculator")
        qt_app.processEvents()
        assert len(controller.activity()) == activity_before + 1
        assert adapter.launched == ["Calculator", "Calculator"]
        find_button(home._card, "New request").click()
        qt_app.processEvents()
        # Web search opens the fixed Google URL; nothing is sent by the app itself.
        QTest.keyClicks(home._prompt, "search for C++ & Swift")
        QTest.keyClick(home._prompt, Qt.Key.Key_Return)
        qt_app.processEvents()
        assert adapter.opened_urls == ["https://www.google.com/search?q=C%2B%2B%20%26%20Swift"]
        assert controller.snapshot().state == "finished"
        # Clear history keeps the UI consistent.
        find_button(home._card, "New request").click()
        qt_app.processEvents()
        controller.clear_activity()
        qt_app.processEvents()
        assert controller.activity() == []
        home.close()
    finally:
        controller.shutdown()


def test_local_failures_and_blocked_apps_are_honest(qt_app, tmp_path, monkeypatch):
    adapter = StubAdapter(apps=["Calculator", "Terminal"])
    controller = make_controller(tmp_path, monkeypatch, adapter=adapter)
    try:
        controller.refresh_capabilities_sync()
        home = HomeWindow(controller)
        home.show()
        qt_app.processEvents()
        # Opening Terminal is never a local action and is blocked from the agent path too.
        QTest.keyClicks(home._prompt, "Open Terminal")
        QTest.keyClick(home._prompt, Qt.Key.Key_Return)
        qt_app.processEvents()
        assert adapter.launched == []
        snap = controller.snapshot()
        assert snap.state == "stopped"
        assert home._stack.currentIndex() == 1
        assert "model" in snap.reason.lower() or "key" in snap.reason.lower() or "provider" in snap.reason.lower()
        find_button(home._card, "New request").click()
        qt_app.processEvents()
        # A launch error is reported, not swallowed.
        adapter.launch_error = RuntimeError("launcher exploded")
        QTest.keyClicks(home._prompt, "Open Calculator")
        QTest.keyClick(home._prompt, Qt.Key.Key_Return)
        qt_app.processEvents()
        assert "launcher exploded" in controller.snapshot().reason
        assert controller.snapshot().phase.kind.value == "failed"
        # Empty or invalid input shows a notice in the hint and does not start anything.
        controller.submit_request("   ")
        qt_app.processEvents()
        assert controller.snapshot().state == "stopped"  # unchanged previous result
        assert controller.activity()[-1].request != ""
        home.close()
    finally:
        controller.shutdown()


def test_agent_task_approval_question_pause_and_stop_ui(qt_app, tmp_path, monkeypatch):
    screen1 = ScreenState(
        app="Calculator",
        window="Calculator",
        lines=(
            ScreenControl(1, ControlKind.BUTTON, "Delete"),
            ScreenControl(2, ControlKind.BUTTON, "1"),
            ScreenControl(3, ControlKind.FIELD, "Note", value=""),
        ),
    )
    screen2 = ScreenState(app="Calculator", window="Calculator", lines=(ScreenControl(1, ControlKind.BUTTON, "Delete"), ScreenControl(2, ControlKind.BUTTON, "1"), "Deleted"))
    adapter = StubAdapter(screens=[screen1, screen2])
    controller = make_controller(tmp_path, monkeypatch, adapter=adapter)
    try:
        controller.providers.settings.models[LOCAL] = "local-test"
        brain = ScriptedBrain(
            [
                '{"do":"click","id":1}',  # Delete -> serious approval
                '{"do":"ask","text":"Which note should I use?"}',
                '{"do":"answer","text":"Done with the note."}',
            ]
        )
        controller.providers.brain_for_task = lambda pid=None: V2Brain(brain)
        controller.refresh_capabilities_sync()
        home = HomeWindow(controller)
        home.resize(760, 840)
        home.show()
        qt_app.processEvents()
        home._prompt.setText("open Calculator and tidy it")
        home._submit_prompt()
        assert pump_until(qt_app, lambda: controller.snapshot().approval is not None, timeout=4.0)
        qt_app.processEvents()
        assert home._stack.currentIndex() == 1
        assert home._card._approval_card.isVisible()
        assert home._card._approval_title.text() == "Click “Delete”"
        assert "hard to undo" in home._card._approval_reason.text()
        assert "Delete" in " ".join(lbl.text() for lbl in home._card._approval_card.findChildren(QLabel))
        assert controller.privacy_label().startswith("Local model")
        # Decline with the UI button.
        find_button(home._card._approval_card, "Don't allow").click()
        qt_app.processEvents()
        assert pump_until(qt_app, lambda: controller.snapshot().question is not None, timeout=4.0)
        assert adapter.performed == []
        log_outcomes = [e.outcome for e in controller.snapshot().log]
        assert "declined" in log_outcomes
        # Answer the question in the card.
        assert home._card._question_card.isVisible()
        assert home._card._question_label.text() == "Which note should I use?"
        assert home._card._answer_button.isEnabled() is False
        QTest.keyClicks(home._card._answer_edit, "the grocery note")
        assert home._card._answer_button.isEnabled() is True
        home._card._answer_button.click()
        qt_app.processEvents()
        assert pump_until(qt_app, lambda: controller.snapshot().state == "finished", timeout=4.0)
        qt_app.processEvents()
        assert controller.snapshot().answer == "Done with the note."
        assert "User's answer to \"Which note should I use?\": the grocery note" in brain.prompts[-1][1]
        assert home._card._answer_label.isVisible()
        assert "Done with the note." in home._card._answer_label.text()
        assert controller.activity()[-1].outcome == "done"
        find_button(home._card, "New request").click()
        qt_app.processEvents()
        assert home._stack.currentIndex() == 0

        # Pause/resume through the UI while the worker holds before acting.
        import threading

        gate = threading.Event()
        started = threading.Event()

        def slow_reply(cancel_event):
            started.set()
            gate.wait(3)
            return '{"do":"click","id":2}', 5

        brain2 = ScriptedBrain([slow_reply, '{"do":"answer","text":"Clicked one."}'])
        controller.providers.brain_for_task = lambda pid=None: V2Brain(brain2)
        adapter.observe_calls = 0
        adapter._screen_index = 0
        adapter.performed.clear()
        home._prompt.setText("in Calculator press one")
        home._submit_prompt()
        assert pump_until(qt_app, lambda: started.is_set(), timeout=3.0)
        qt_app.processEvents()
        assert home._card._pause_button.isVisible()
        home._card._pause_button.click()
        qt_app.processEvents()
        assert controller.snapshot().paused is True
        assert home._card._paused_banner.isVisible()
        assert home._card._resume_button.isVisible()
        gate.set()
        # While paused, the action is held.
        time.sleep(0.25)
        qt_app.processEvents()
        assert adapter.performed == []
        home._card._resume_button.click()
        assert pump_until(qt_app, lambda: controller.snapshot().state == "finished", timeout=4.0)
        assert len(adapter.performed) == 1
        find_button(home._card, "New request").click()
        qt_app.processEvents()

        # Stop a task that is waiting for the provider.
        wait_gate = threading.Event()

        def waiting_reply(cancel_event):
            deadline = time.monotonic() + 3
            while time.monotonic() < deadline:
                if cancel_event is not None and cancel_event.is_set():
                    from windwake_desktop.core.types import Problem

                    raise Problem("Stopped.")
                time.sleep(0.02)
            return '{"do":"answer","text":"late"}', 1

        brain3 = ScriptedBrain([waiting_reply])
        controller.providers.brain_for_task = lambda pid=None: V2Brain(brain3)
        adapter.observe_calls = 0
        adapter._screen_index = 0
        home._prompt.setText("do something slow")
        home._submit_prompt()
        assert pump_until(qt_app, lambda: brain3.calls == 1, timeout=3.0)
        qt_app.processEvents()
        find_button(home._card, "Stop").click()
        assert pump_until(qt_app, lambda: controller.snapshot().state == "stopped", timeout=3.0)
        qt_app.processEvents()
        assert controller.snapshot().reason == "Stopped."
        assert "Stopped." in home._card._reason_label.text()
        home.close()
    finally:
        controller.shutdown()


class V2Brain:
    """Adapts ScriptedBrain to the ProviderBrain-like object the controller labels."""

    class _Sel:
        kind = "local"
        provider_name = "Local model"
        model_id = "local-test"
        provider_id = LOCAL

    selection = _Sel()

    def __init__(self, inner):
        self.inner = inner

    def reply(self, system, user, cancel_event=None):
        return self.inner.reply(system, user, cancel_event)


def test_quick_bar_prompt_and_auto_show_for_approval(qt_app, tmp_path, monkeypatch):
    screen = ScreenState(
        app="Calculator",
        window="Calculator",
        lines=(ScreenControl(1, ControlKind.BUTTON, "Delete"),),
    )
    adapter = StubAdapter(screens=[screen, screen])
    controller = make_controller(tmp_path, monkeypatch, adapter=adapter)
    try:
        controller.refresh_capabilities_sync()
        bar = QuickBarWindow(controller)
        bar.toggle()
        qt_app.processEvents()
        assert bar.isVisible()
        assert bar._page_index == 0
        assert bar._prompt._placeholder.isVisible()
        assert bar.height() < 240
        # Local percentage works from the bar.
        QTest.keyClicks(bar._prompt, "What is 10% of 50?")
        QTest.keyClick(bar._prompt, Qt.Key.Key_Return)
        qt_app.processEvents()
        snap = controller.snapshot()
        assert snap.state == "finished" and snap.answer == "10% of 50 = 5."
        assert bar._page_index == 1
        find_button(bar._card_view, "New request").click()
        qt_app.processEvents()
        assert bar._page_index == 0
        assert bar._prompt._placeholder.isVisible()
        # Escape on an empty bar hides it.
        QTest.keyClick(bar, Qt.Key.Key_Escape)
        qt_app.processEvents()
        assert not bar.isVisible()
        # A task that needs approval brings the hidden bar back automatically.
        controller.providers.settings.models[LOCAL] = "local-test"
        brain = ScriptedBrain(['{"do":"click","id":1}', '{"do":"answer","text":"ok"}'])
        controller.providers.brain_for_task = lambda pid=None: V2Brain(brain)
        controller.submit_request("tidy calculator")
        assert pump_until(qt_app, lambda: controller.snapshot().approval is not None, timeout=4.0)
        assert pump_until(qt_app, lambda: bar.isVisible(), timeout=1.0)
        qt_app.processEvents()
        assert bar._page_index == 1
        assert bar._card_view._approval_card.isVisible()
        # Escape while active stops the task (does not just hide).
        QTest.keyClick(bar, Qt.Key.Key_Escape)
        qt_app.processEvents()
        assert controller.snapshot().state == "stopped"
        assert controller.snapshot().reason == "Stopped with Esc."
        bar.close()
    finally:
        controller.shutdown()


def test_voice_preview_auto_run_blocked_approval_and_stop(qt_app, tmp_path, monkeypatch):
    speech = FakeSpeech(next_transcript="open Calculator")
    adapter = StubAdapter(apps=["Calculator", "Files"])
    controller = make_controller(tmp_path, monkeypatch, adapter=adapter, speech=speech)
    try:
        controller.refresh_capabilities_sync()
        home = HomeWindow(controller)
        home.resize(760, 840)
        home.show()
        qt_app.processEvents()
        # Start listening from the UI; preview then auto-runs after the grace delay.
        home._mic_button.click()
        qt_app.processEvents()
        assert controller.speech_status()["listening"] is True
        assert home._ribbon._live is True
        assert controller.start_listening() is False  # already listening
        speech.next_transcript = "open Calculator"
        home._mic_button.click()  # stop and transcribe
        assert pump_until(qt_app, lambda: home._prompt.text() == "open Calculator", timeout=3.0)
        # Typing cancels the pending voice preview instead of letting it run.
        QTest.keyClicks(home._prompt, " please")
        assert controller.has_pending_speech_preview() is False
        time.sleep(1.35)
        qt_app.processEvents()
        assert adapter.launched == []
        home._prompt.clear()
        home._refresh_idle_state()
        # Full voice preview auto-run.
        speech.next_transcript = "open calculator"
        controller.start_listening()
        controller.stop_listening()
        assert pump_until(qt_app, lambda: controller.has_pending_speech_preview(), timeout=3.0)
        qt_app.processEvents()
        assert home._prompt.text() == "open Calculator"
        assert pump_until(qt_app, lambda: adapter.launched == ["Calculator"], timeout=3.0)
        qt_app.processEvents()
        assert controller.snapshot().state == "finished"
        find_button(home._card, "New request").click()
        qt_app.processEvents()
        # A spoken "yes" is blocked, never treated as approval.
        notices = []
        controller.speechNotice.connect(notices.append)
        speech.next_transcript = "yes"
        controller.start_listening()
        controller.stop_listening()
        assert pump_until(qt_app, lambda: bool(notices), timeout=3.0)
        assert any("voice approval" in note for note in notices)
        assert controller.snapshot().state == "idle" or controller.snapshot().answer == "15% of 8500 = 1275."
        # Spoken "stop" ends an active task.
        import threading

        def wait_for_cancel(cancel_event):
            deadline = time.monotonic() + 3
            while time.monotonic() < deadline:
                if cancel_event is not None and cancel_event.is_set():
                    from windwake_desktop.core.types import Problem

                    raise Problem("Stopped.")
                time.sleep(0.02)
            return '{"do":"answer","text":"late"}', 1

        controller.providers.settings.models[LOCAL] = "local-test"
        brain = ScriptedBrain([wait_for_cancel])
        controller.providers.brain_for_task = lambda pid=None: V2Brain(brain)
        controller.submit_request("do something slow")
        assert pump_until(qt_app, lambda: brain.calls == 1, timeout=3.0)
        speech.next_transcript = "stop"
        controller.start_listening()
        controller.stop_listening()
        assert pump_until(qt_app, lambda: controller.snapshot().state == "stopped", timeout=3.0)
        assert controller.snapshot().reason == "Stopped by voice."
        home.close()
    finally:
        controller.shutdown()


def test_end_to_end_local_provider_task_through_real_http_and_ui(qt_app, tmp_path, monkeypatch):
    """Controller -> real ProviderHttp -> loopback mock -> engine -> UI card."""
    from test_providers import MockServer

    server = MockServer()
    screen = ScreenState(app="Calculator", window="Calculator", lines=(ScreenControl(1, ControlKind.BUTTON, "1"),))
    adapter = StubAdapter(apps=["Calculator"], screens=[screen, screen])
    controller = make_controller(tmp_path, monkeypatch, adapter=adapter)
    try:
        controller.set_provider(LOCAL)
        controller.set_provider_endpoint(LOCAL, server.base_url)
        controller.select_provider_model(LOCAL, "local-test-model")
        controller.refresh_capabilities_sync()
        home = HomeWindow(controller)
        home.show()
        qt_app.processEvents()
        controller.submit_request("in Calculator say OK")
        assert pump_until(qt_app, lambda: controller.snapshot().state == "finished", timeout=5.0)
        qt_app.processEvents()
        snap = controller.snapshot()
        assert snap.answer == "OK"
        assert snap.tokens == 42
        assert controller.privacy_label().startswith("Local model · local-test-model")
        assert controller.tokens_session() == 42
        post = [r for r in server.requests if r["method"] == "POST"][-1]
        assert post["path"] == "/v1/chat/completions"
        assert post["body"]["model"] == "local-test-model"
        assert "SCREEN of Calculator" in post["body"]["messages"][1]["content"]
        assert "Authorization" not in post["headers"]
        assert home._card._answer_label.text() == "OK"
        assert controller.activity()[-1].outcome == "done"
        home.close()
    finally:
        server.close()
        controller.shutdown()


class TestServer:
    pass


def test_settings_general_permissions_voice_and_ai(qt_app, tmp_path, monkeypatch):
    from test_providers import MockServer

    speech = FakeSpeech(ready=False)
    adapter = StubAdapter()
    controller = make_controller(tmp_path, monkeypatch, adapter=adapter, speech=speech)
    server = MockServer()
    try:
        controller.refresh_capabilities_sync()
        dialog = SettingsDialog(controller, "general")
        dialog.show()
        qt_app.processEvents()
        # General page: appearance combo, reduce motion, history toggle, remote notice reset.
        combo = dialog._appearance_combo
        idx = combo.findData("light")
        combo.setCurrentIndex(idx)
        qt_app.processEvents()
        assert controller.appearance() == "light" and theme().is_dark is False
        combo.setCurrentIndex(combo.findData("dark"))
        qt_app.processEvents()
        dialog.select_page("general")
        qt_app.processEvents()
        find_switch(dialog, "settings_reduce_motion_switch").click()
        qt_app.processEvents()
        assert controller.reduce_motion() is True
        find_switch(dialog, "settings_history_switch").click()
        qt_app.processEvents()
        assert controller.uses_browser_history() is False
        controller.acknowledge_remote_notice()
        find_button(dialog, "Show notice").click()
        qt_app.processEvents()
        assert controller.remote_notice_acknowledged() is False
        assert "Shortcuts" in dialog._hotkey_status_label.text() or "shortcut" in dialog._hotkey_status_label.text().lower()

        # Permissions page: approval switches and capability rows.
        dialog.select_page("permissions")
        qt_app.processEvents()
        everyday = find_switch(dialog, "settings_everyday_switch")
        serious = find_switch(dialog, "settings_serious_switch")
        everyday.click()
        qt_app.processEvents()
        assert controller.approvals().everyday is True
        assert serious.isChecked() is True and serious.isEnabled() is False
        everyday.click()
        qt_app.processEvents()
        assert controller.approvals().everyday is False and serious.isEnabled() is True
        serious.click()
        qt_app.processEvents()
        assert controller.approvals().serious is False
        # Capability blocks show truthful labels.
        text = " ".join(lbl.text() for lbl in dialog.findChildren(QLabel))
        assert "Desktop observation & control" in text
        assert "No background collection" in text
        # Check again refreshes capabilities asynchronously.
        dialog._check_capabilities()
        assert pump_until(qt_app, lambda: not controller._capabilities_loading, timeout=3.0)
        qt_app.processEvents()

        # Voice page: fields, save, fake recording test lifecycle.
        dialog.select_page("voice")
        qt_app.processEvents()
        dialog._engine_edit.setText("/fake/whisper-cli")
        dialog._model_edit.setText("/fake/ggml.bin")
        dialog._speech_save_button.click()
        qt_app.processEvents()
        assert speech.configured == ("/fake/whisper-cli", "/fake/ggml.bin", "auto")
        assert controller.prefs.speech_engine == "/fake/whisper-cli"
        assert dialog._voice_test_button.isEnabled() is True
        speech.next_transcript = "open calculator"
        dialog._voice_test_button.click()
        qt_app.processEvents()
        assert speech.recording is True
        assert dialog._voice_test_button.text() == "Stop and transcribe"
        dialog._voice_test_button.click()
        assert pump_until(qt_app, lambda: "Transcript" in dialog._voice_test_transcript.text(), timeout=3.0)
        assert "open calculator" in dialog._voice_test_transcript.text()
        assert speech.configured[2] == "auto"
        speech.next_transcript = "open calculator"

        # AI page: provider switch, endpoint validation, catalog refresh, model select, test, save/remove key.
        dialog.select_page("ai")
        qt_app.processEvents()
        assert dialog._provider_combo.currentData() == LOCAL
        dialog._endpoint_edit.setText(server.base_url)
        dialog._endpoint_apply.click()
        qt_app.processEvents()
        assert controller.provider_endpoint(LOCAL) == server.base_url
        dialog._refresh_button.click()
        assert pump_until(qt_app, lambda: not controller.catalog_is_busy(LOCAL) and controller.provider_snapshot(LOCAL) is not None, timeout=4.0)
        qt_app.processEvents()
        assert dialog._models_list.count() >= 2
        ids = [dialog._models_list.item(i).data(Qt.ItemDataRole.UserRole) for i in range(dialog._models_list.count())]
        assert "local-test-model" in ids
        dialog._models_list.setCurrentRow(ids.index("local-test-model"))
        assert pump_until(qt_app, lambda: controller.selected_model_id(LOCAL) == "local-test-model", timeout=2.0)
        qt_app.processEvents()
        assert "local-test-model" in dialog._current_model_label.text()
        # Manual model ID.
        dialog._manual_model.setText("my-custom-model")
        dialog._manual_button.click()
        qt_app.processEvents()
        assert controller.selected_model_id(LOCAL) == "my-custom-model"
        assert "my-custom-model" in dialog._current_model_label.text()
        # Connection test against the loopback mock.
        dialog._manual_model.setText("local-test-model")
        dialog._manual_button.click()
        qt_app.processEvents()
        test_btn = dialog._test_button
        test_btn.click()
        assert pump_until(qt_app, lambda: not controller.test_is_busy(LOCAL) and controller.test_result(LOCAL) is not None, timeout=5.0)
        qt_app.processEvents()
        result = controller.test_result(LOCAL)
        assert result.ok is True
        assert "Connected" in dialog._test_status.text()
        assert controller.tokens_session() >= 42
        assert "Tokens this session" in dialog._tokens_label.text()

        # Switch to custom cloud provider: http rejected, https accepted, key saved/removed.
        dialog._provider_combo.setCurrentIndex(dialog._provider_combo.findData(OPENAI_COMPATIBLE))
        qt_app.processEvents()
        assert controller.provider_id() == OPENAI_COMPATIBLE
        dialog._endpoint_edit.setText("http://insecure.example/v1")
        dialog._endpoint_apply.click()
        qt_app.processEvents()
        assert dialog._endpoint_error.isVisible() and "https" in dialog._endpoint_error.text()
        dialog._endpoint_edit.setText("https://api.example.com/v1")
        dialog._endpoint_apply.click()
        qt_app.processEvents()
        assert dialog._endpoint_error.isVisible() is False
        assert controller.provider_endpoint(OPENAI_COMPATIBLE) == "https://api.example.com/v1"
        QTest.keyClicks(dialog._key_edit, "sk-ui-test-secret-123456")
        dialog._key_save_button.click()
        qt_app.processEvents()
        assert controller.key_status(OPENAI_COMPATIBLE) == "saved"
        assert controller.key_is_saved(OPENAI_COMPATIBLE) is True
        assert "Saved in" in dialog._key_status.text()
        assert "sk-ui-test-secret-123456" not in (tmp_path / "prefs.json").read_text()
        dialog._key_remove_button.click()
        qt_app.processEvents()
        assert controller.key_status(OPENAI_COMPATIBLE) == "missing"
        dialog.close()
        qt_app.processEvents()
    finally:
        server.close()
        controller.shutdown()


def find_switch(root, name):
    from windwake_desktop.ui.widgets import ToggleSwitch

    for widget in root.findChildren(ToggleSwitch):
        if widget.objectName() == name:
            return widget
    raise AssertionError(f"switch {name} not found")


def test_widgets_ribbon_progress_and_reduced_motion(qt_app):
    from windwake_desktop.ui.widgets import AirflowProgressLine, AirflowRibbon, ToggleSwitch

    theme().set("dark", False)
    ribbon = AirflowRibbon(96)
    ribbon.show()
    ribbon.set_live(True)
    qt_app.processEvents()
    assert ribbon._timer.isActive() is True
    assert not ribbon.grab().isNull()
    controller = None
    theme().set("dark", True)
    qt_app.processEvents()
    assert ribbon._timer.isActive() is False
    theme().set("dark", False)
    qt_app.processEvents()
    ribbon.set_level(0.8)
    assert not ribbon.grab().isNull()
    progress = AirflowProgressLine()
    progress.resize(200, 3)
    progress.show()
    qt_app.processEvents()
    assert progress._timer.isActive() is not False  # active unless reduce motion/offscreen hidden
    assert not progress.grab().isNull()
    toggle = ToggleSwitch()
    toggle.resize(toggle.sizeHint())
    assert not toggle.grab().isNull()
    ribbon.close()
    progress.close()


def test_home_footer_elision_keeps_full_tooltip_and_accessibility_at_500px(qt_app, tmp_path, monkeypatch):
    from PySide6.QtGui import QAccessible

    long_model = "very-long-local-model-name-for-narrow-footer"
    long_speech = "whisper-large-v3-turbo-multilingual-quantized"
    speech = FakeSpeech(ready=True)
    controller = make_controller(tmp_path, monkeypatch, speech=speech)
    try:
        controller.providers.settings.models[LOCAL] = long_model
        monkeypatch.setattr(controller, "speech_label", lambda: long_speech)
        home = HomeWindow(controller)
        home.resize(500, 640)
        home.show()
        qt_app.processEvents()

        provider_full = "AI · " + controller.provider_summary()
        speech_full = "Speech · " + long_speech

        assert long_model not in home._provider_button.text()
        assert home._provider_button.text().endswith("…")
        assert long_model in home._provider_button.toolTip()
        assert home._provider_button.accessibleName() == provider_full
        assert home._provider_button.accessibleDescription() == "Open AI provider and model settings"

        provider_iface = QAccessible.queryAccessibleInterface(home._provider_button)
        if provider_iface is not None:
            assert provider_iface.text(QAccessible.Text.Name) == provider_full
            assert provider_iface.text(QAccessible.Text.Description) == "Open AI provider and model settings"

        assert long_speech not in home._speech_button.text()
        assert home._speech_button.text().endswith("…")
        assert long_speech in home._speech_button.toolTip()
        assert home._speech_button.accessibleName() == speech_full
        assert home._speech_button.accessibleDescription() == "Open local speech settings"

        speech_iface = QAccessible.queryAccessibleInterface(home._speech_button)
        if speech_iface is not None:
            assert speech_iface.text(QAccessible.Text.Name) == speech_full
            assert speech_iface.text(QAccessible.Text.Description) == "Open local speech settings"

        home.resize(760, 840)
        qt_app.processEvents()
        assert home._provider_button.text() == provider_full
        assert home._speech_button.text() == speech_full
        assert home._provider_button.accessibleName() == provider_full
        assert home._speech_button.accessibleName() == speech_full
        home.close()
    finally:
        controller.shutdown()
