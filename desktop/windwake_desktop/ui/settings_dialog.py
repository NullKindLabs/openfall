"""Windwake Settings dialog: General, Voice, AI provider/models, Permissions."""

from __future__ import annotations

from datetime import datetime
from typing import Callable, Optional

from PySide6.QtCore import QSize, Qt, QTimer
from PySide6.QtWidgets import (
    QComboBox,
    QDialog,
    QFileDialog,
    QFrame,
    QGridLayout,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QListWidget,
    QListWidgetItem,
    QScrollArea,
    QSizePolicy,
    QStackedWidget,
    QVBoxLayout,
    QWidget,
)

from ..core.providers import (
    LOCAL,
    OPENAI_COMPATIBLE,
    OPENCODE_CONSOLE,
    OPENCODE_GO,
    PROVIDERS,
    ProviderError,
    provider as provider_descriptor,
)
from ..core.storage import app_data_dir
from .controller import AppController
from .theme import rgba, theme
from .widgets import AirflowBackdrop, AirflowComboBox, Card, Divider, PillButton, ToggleSwitch, make_label, set_tone


class _CurrentPageStack(QStackedWidget):
    def sizeHint(self) -> QSize:  # noqa: N802
        widget = self.currentWidget()
        return widget.sizeHint() if widget is not None else super().sizeHint()

    def minimumSizeHint(self) -> QSize:  # noqa: N802
        widget = self.currentWidget()
        return widget.minimumSizeHint() if widget is not None else super().minimumSizeHint()

PAGE_KEYS = ("general", "voice", "ai", "permissions")
PAGE_TITLES = {"general": "General", "voice": "Voice", "ai": "AI", "permissions": "Permissions"}


class SettingsDialog(QDialog):
    def __init__(self, controller: AppController, page: str = "", parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.c = controller
        self._page = "general"
        self._updating = False
        self._updating_ai = False
        self._updating_perms = False
        self._ai_built = False
        self._voice_built = False
        self._perms_built = False
        self._general_built = False
        self._custom_kept: Optional[str] = None
        self._last_test_text: tuple[str, str] = ("", "")

        self.setWindowTitle("Windwake Settings")
        self.setModal(False)
        self.resize(760, 780)
        self.setMinimumSize(600, 520)

        root_wrap = QVBoxLayout(self)
        root_wrap.setContentsMargins(0, 0, 0, 0)
        root_wrap.setSpacing(0)
        self._backdrop = AirflowBackdrop(self)
        root_wrap.addWidget(self._backdrop)

        outer = QVBoxLayout(self._backdrop)
        outer.setContentsMargins(22, 18, 22, 18)
        outer.setSpacing(12)
        header = QHBoxLayout()
        header.setContentsMargins(0, 0, 0, 0)
        header.addWidget(make_label("Settings", 20, 600, "ink", family="sans"))
        header.addStretch(1)
        close = PillButton("Done", "ghost")
        close.clicked.connect(self.close)
        header.addWidget(close)
        outer.addLayout(header)

        body = QHBoxLayout()
        body.setContentsMargins(0, 0, 0, 0)
        body.setSpacing(16)
        sidebar = QVBoxLayout()
        sidebar.setContentsMargins(0, 0, 0, 0)
        sidebar.setSpacing(6)
        self._page_buttons: dict[str, PillButton] = {}
        for key in PAGE_KEYS:
            button = PillButton(PAGE_TITLES[key], "ghost")
            button.setFixedWidth(132)
            button.setObjectName(f"settings_tab_{key}")
            button.clicked.connect(lambda _checked=False, k=key: self.select_page(k))
            sidebar.addWidget(button)
            self._page_buttons[key] = button
        sidebar.addStretch(1)
        about = make_label("Windwake desktop\n0.2.0", 11, 400, "quiet", wrap=True)
        sidebar.addWidget(about)
        body.addLayout(sidebar)

        self._scroll = QScrollArea()
        self._scroll.setWidgetResizable(True)
        self._scroll.setFrameShape(QFrame.Shape.NoFrame)
        self._scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self._stack = _CurrentPageStack()
        self._pages: dict[str, QWidget] = {}
        for key in PAGE_KEYS:
            page_widget = self._build_page(key)
            self._pages[key] = page_widget
            self._stack.addWidget(page_widget)
        self._scroll.setWidget(self._stack)
        body.addWidget(self._scroll, 1)
        outer.addLayout(body, 1)

        # Controller signals
        self.c.prefsChanged.connect(self._on_prefs_changed)
        self.c.providerChanged.connect(self._on_provider_changed)
        self.c.catalogChanged.connect(self._on_catalog_changed)
        self.c.catalogBusy.connect(self._on_catalog_busy)
        self.c.testChanged.connect(self._on_test_changed)
        self.c.tokensChanged.connect(self._on_tokens_changed)
        self.c.speechChanged.connect(self._on_speech_changed)
        self.c.speechTestTick.connect(self._on_speech_test_tick)
        self.c.speechTestFinished.connect(self._on_speech_test_finished)
        self.c.capabilitiesChanged.connect(self._on_capabilities_changed)
        self.c.hotkeyStatusChanged.connect(self._on_hotkey_status_changed)
        self.c.notice.connect(self._on_notice)

        self.select_page(page if page in PAGE_KEYS else "general")

    # --- Generic helpers -----------------------------------------------------
    def _build_page(self, key: str) -> QWidget:
        if key == "general":
            return self._build_general()
        if key == "voice":
            return self._build_voice()
        if key == "ai":
            return self._build_ai()
        return self._build_permissions()

    def select_page(self, key: str) -> None:
        if key not in PAGE_KEYS:
            key = "general"
        self._page = key
        self._stack.setCurrentWidget(self._pages[key])
        self._stack.updateGeometry()
        self._scroll.verticalScrollBar().setValue(0)
        for page_key, button in self._page_buttons.items():
            button.set_variant("primary" if page_key == key else "ghost")
        if key == "general":
            self._refresh_general()
        elif key == "voice":
            self._refresh_voice()
        elif key == "ai":
            self._populate_ai()
        elif key == "permissions":
            self._refresh_permissions()

    def _page_layout(self) -> QVBoxLayout:
        page = QWidget()
        layout = QVBoxLayout(page)
        layout.setContentsMargins(2, 2, 12, 18)
        layout.setSpacing(14)
        return layout, page

    def _section_card(self, title: Optional[str], subtitle: Optional[str] = None) -> tuple[Card, QVBoxLayout]:
        card = Card(radius=14)
        layout = QVBoxLayout(card)
        layout.setContentsMargins(16, 13, 16, 13)
        layout.setSpacing(10)
        if title:
            layout.addWidget(make_label(title, 12, 600, "quiet"))
        if subtitle:
            layout.addWidget(make_label(subtitle, 11.5, 400, "quiet", wrap=True))
        return card, layout

    def _label_block(self, title: str, detail: str = "") -> QVBoxLayout:
        col = QVBoxLayout()
        col.setContentsMargins(0, 0, 0, 0)
        col.setSpacing(2)
        col.addWidget(make_label(title, 13, 500, "ink", wrap=True))
        if detail:
            col.addWidget(make_label(detail, 12, 400, "quiet", wrap=True))
        return col

    def _toggle_row(
        self,
        title: str,
        detail: str,
        checked: bool,
        on_change: Callable[[bool], None],
        *,
        object_name: str = "",
        enabled: bool = True,
    ) -> tuple[QWidget, ToggleSwitch]:
        row = QWidget()
        layout = QHBoxLayout(row)
        layout.setContentsMargins(0, 2, 0, 2)
        layout.setSpacing(12)
        layout.addLayout(self._label_block(title, detail), 1)
        switch = ToggleSwitch()
        if object_name:
            switch.setObjectName(object_name)
        switch.setAccessibleName(title)
        switch.setChecked(bool(checked))
        switch.setEnabled(enabled)
        switch.toggled.connect(on_change)
        layout.addWidget(switch, 0, Qt.AlignmentFlag.AlignVCenter)
        return row, switch

    def _divider_holder(self) -> QWidget:
        holder = QWidget()
        layout = QVBoxLayout(holder)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.addWidget(Divider())
        return holder

    # --- General -------------------------------------------------------------
    def _build_general(self) -> QWidget:
        layout, page = self._page_layout()

        card, card_layout = self._section_card("Appearance & motion")
        self._appearance_combo = AirflowComboBox()
        self._appearance_combo.setMinimumWidth(124)
        self._appearance_combo.setObjectName("settings_appearance_combo")
        for value, label in (("dark", "Dark"), ("light", "Light"), ("system", "System")):
            self._appearance_combo.addItem(label, value)
        self._appearance_combo.currentIndexChanged.connect(self._on_appearance_changed)
        row = QWidget()
        row_layout = QHBoxLayout(row)
        row_layout.setContentsMargins(0, 2, 0, 2)
        row_layout.setSpacing(12)
        row_layout.addLayout(
            self._label_block("Appearance", "Dark Airflow is preferred at first launch. Light and System keep equal contrast."), 1
        )
        row_layout.addWidget(self._appearance_combo, 0)
        card_layout.addWidget(row)
        card_layout.addWidget(self._divider_holder())
        reduce_row, _ = self._toggle_row(
            "Reduce motion",
            "Keeps the ribbon, waveform badge and progress line static.",
            self.c.reduce_motion(),
            self._on_reduce_motion,
            object_name="settings_reduce_motion_switch",
        )
        card_layout.addWidget(reduce_row)
        layout.addWidget(card)

        card, card_layout = self._section_card("Keyboard")
        self._hotkey_switch: Optional[ToggleSwitch] = None
        hotkey_row, self._hotkey_switch = self._toggle_row(
            "Open the bar with Ctrl+Alt+Space",
            "Works over other apps. The bar stays until you close it.",
            self.c.hotkey_enabled(),
            self._on_hotkey_toggle,
            object_name="settings_hotkey_switch",
        )
        card_layout.addWidget(hotkey_row)
        self._hotkey_status_label = make_label("", 11.5, 400, "quiet", wrap=True)
        card_layout.addWidget(self._hotkey_status_label)
        if self.c.hotkey_portal_available():
            card_layout.addWidget(self._divider_holder())
            bind_row = QWidget()
            bind_layout = QHBoxLayout(bind_row)
            bind_layout.setContentsMargins(0, 2, 0, 2)
            bind_layout.setSpacing(12)
            bind_layout.addLayout(
                self._label_block(
                    "Bind global shortcut on Wayland",
                    "The system portal asks for approval once. The binding lasts while Windwake is running.",
                ),
                1,
            )
            self._bind_hotkey_button = PillButton("Bind global shortcut", "ghost")
            self._bind_hotkey_button.setObjectName("settings_bind_hotkey_button")
            self._bind_hotkey_button.clicked.connect(self.c.bind_global_hotkey)
            bind_layout.addWidget(self._bind_hotkey_button, 0)
            card_layout.addWidget(bind_row)
        layout.addWidget(card)

        card, card_layout = self._section_card("Sites & privacy")
        history_row, _ = self._toggle_row(
            "Find my sites in the browser history",
            "“Open my CI dashboard” is matched on this computer, read-only. For longer tasks, up to five matching page names and addresses (no query strings) can go to your AI provider.",
            self.c.uses_browser_history(),
            self.c.set_uses_browser_history,
            object_name="settings_history_switch",
        )
        card_layout.addWidget(history_row)
        card_layout.addWidget(self._divider_holder())
        notice_row = QWidget()
        notice_layout = QHBoxLayout(notice_row)
        notice_layout.setContentsMargins(0, 2, 0, 2)
        notice_layout.setSpacing(12)
        notice_layout.addLayout(
            self._label_block(
                "Remote data notice",
                "Shows the “What remote tasks can send” disclosure on Home again.",
            ),
            1,
        )
        notice_button = PillButton("Show notice", "ghost")
        notice_button.clicked.connect(self.c.reset_remote_notice)
        notice_layout.addWidget(notice_button, 0)
        card_layout.addWidget(notice_row)
        layout.addWidget(card)

        card, card_layout = self._section_card("About")
        card_layout.addWidget(make_label("Windwake desktop 0.2.0", 13, 500, "ink"))
        card_layout.addWidget(
            make_label(
                "Windows 11 and Linux desktop app: shared portable engine, native platform adapters and Airflow UI. "
                "The existing macOS SwiftUI app is separate and unchanged. No telemetry or Windwake account.",
                12,
                400,
                "quiet",
                wrap=True,
            )
        )
        layout.addWidget(card)
        layout.addStretch(1)
        self._general_built = True
        return page

    def _refresh_general(self) -> None:
        if not self._general_built:
            return
        self._updating = True
        try:
            index = self._appearance_combo.findData(self.c.appearance())
            if index >= 0:
                self._appearance_combo.setCurrentIndex(index)
            if self._hotkey_switch is not None:
                self._hotkey_switch.setChecked(self.c.hotkey_enabled())
            self._hotkey_status_label.setText(self.c.hotkey_status_text())
            set_tone(self._hotkey_status_label, "quiet")
        finally:
            self._updating = False

    def _on_appearance_changed(self, index: int) -> None:
        if self._updating:
            return
        value = self._appearance_combo.itemData(index)
        if isinstance(value, str):
            self.c.set_appearance(value)

    def _on_reduce_motion(self, checked: bool) -> None:
        if not self._updating:
            self.c.set_reduce_motion(checked)

    def _on_hotkey_toggle(self, checked: bool) -> None:
        if not self._updating:
            self.c.set_hotkey_enabled(checked)

    # --- Voice ---------------------------------------------------------------
    def _build_voice(self) -> QWidget:
        layout, page = self._page_layout()
        card, card_layout = self._section_card("Local speech")
        self._voice_status_label = make_label("", 13, 600, "ink", wrap=True)
        self._voice_detail_label = make_label("", 12, 400, "quiet", wrap=True)
        card_layout.addWidget(self._voice_status_label)
        card_layout.addWidget(self._voice_detail_label)
        card_layout.addWidget(self._divider_holder())

        engine_label = make_label("whisper.cpp engine", 12.5, 500, "ink")
        card_layout.addWidget(engine_label)
        engine_row = QHBoxLayout()
        engine_row.setSpacing(8)
        self._engine_edit = QLineEdit()
        self._engine_edit.setObjectName("settings_engine_edit")
        self._engine_edit.setPlaceholderText("Path to whisper-cli (or whisper-cli.exe on Windows)")
        self._engine_edit.setAccessibleName("whisper.cpp engine path")
        engine_row.addWidget(self._engine_edit, 1)
        engine_browse = PillButton("Browse…", "ghost")
        engine_browse.clicked.connect(self._browse_engine)
        engine_row.addWidget(engine_browse)
        card_layout.addLayout(engine_row)

        model_label = make_label("Model file", 12.5, 500, "ink")
        card_layout.addWidget(model_label)
        model_row = QHBoxLayout()
        model_row.setSpacing(8)
        self._model_edit = QLineEdit()
        self._model_edit.setObjectName("settings_model_edit")
        self._model_edit.setPlaceholderText("Path to a ggml whisper model (.bin)")
        self._model_edit.setAccessibleName("Local speech model file")
        model_row.addWidget(self._model_edit, 1)
        model_browse = PillButton("Browse…", "ghost")
        model_browse.clicked.connect(self._browse_model)
        model_row.addWidget(model_browse)
        card_layout.addLayout(model_row)

        language_row = QHBoxLayout()
        language_row.setSpacing(8)
        language_row.addWidget(make_label("Language", 12.5, 500, "ink"), 1)
        self._language_combo = AirflowComboBox()
        self._language_combo.setObjectName("settings_language_combo")
        for value, label in (
            ("auto", "Auto-detect"),
            ("en", "English"),
            ("es", "Spanish"),
            ("fr", "French"),
            ("de", "German"),
            ("hi", "Hindi"),
            ("ja", "Japanese"),
            ("zh", "Chinese"),
            ("pt", "Portuguese"),
            ("it", "Italian"),
        ):
            self._language_combo.addItem(label, value)
        language_row.addWidget(self._language_combo, 0)
        card_layout.addLayout(language_row)

        save_row = QHBoxLayout()
        save_row.addStretch(1)
        self._speech_save_button = PillButton("Save speech settings", "primary")
        self._speech_save_button.setObjectName("settings_save_speech")
        self._speech_save_button.clicked.connect(self._save_speech)
        save_row.addWidget(self._speech_save_button)
        card_layout.addLayout(save_row)
        layout.addWidget(card)

        card, card_layout = self._section_card("Microphone test")
        card_layout.addWidget(
            make_label(
                "Records only while you press Record test. The private temporary WAV is deleted after local transcription. "
                "The transcript is shown here and is not run automatically.",
                12,
                400,
                "quiet",
                wrap=True,
            )
        )
        self._voice_test_status = make_label("", 12.5, 500, "ink", wrap=True)
        card_layout.addWidget(self._voice_test_status)
        self._voice_test_transcript = make_label("", 13, 400, "ink", wrap=True, selectable=True)
        card_layout.addWidget(self._voice_test_transcript)
        test_row = QHBoxLayout()
        test_row.addStretch(1)
        self._voice_test_button = PillButton("Record test", "primary")
        self._voice_test_button.setObjectName("settings_voice_test_button")
        self._voice_test_button.clicked.connect(self._toggle_voice_test)
        test_row.addWidget(self._voice_test_button)
        card_layout.addLayout(test_row)
        layout.addWidget(card)

        note = card = Card(radius=14)
        note_layout = QVBoxLayout(note)
        note_layout.setContentsMargins(14, 11, 14, 11)
        note_layout.addWidget(
            make_label(
                "Always-on wake phrase (“Hey Windwake”) is not available on Windows/Linux desktop. "
                "The microphone runs only while you are listening, and audio is never sent to an AI provider. "
                "No models are bundled or downloaded automatically.",
                11.5,
                400,
                "quiet",
                wrap=True,
            )
        )
        layout.addWidget(note)
        layout.addStretch(1)
        self._voice_built = True
        self._populate_voice_fields()
        return page

    def _populate_voice_fields(self) -> None:
        if not self._voice_built:
            return
        status = self.c.speech_status()
        self._engine_edit.setText(self.c.prefs.speech_engine)
        self._model_edit.setText(self.c.prefs.speech_model)
        index = self._language_combo.findData(self.c.prefs.speech_language)
        if index >= 0:
            self._language_combo.setCurrentIndex(index)
        self._refresh_voice()

    def _refresh_voice(self) -> None:
        if not self._voice_built:
            return
        status = self.c.speech_status()
        summary = {
            "ready": "Ready · local transcription on this computer",
            "needs_model": "Needs a model file",
            "needs_engine": "Needs the whisper.cpp engine",
            "needs_setup": "Not set up",
        }.get(status["state"], status["state"])
        self._voice_status_label.setText(summary)
        set_tone(self._voice_status_label, "moss" if status["ready"] else "amber")
        mic_part = f"Microphone: {status['microphone']}." if status["microphone_available"] else "Microphone capture: unavailable."
        extra = ""
        if status["engine_found"]:
            extra += f"\nEngine: {status['engine_path']}"
        if status["model_found"]:
            extra += f"\nModel: {status['model_path']}"
        self._voice_detail_label.setText(f"{status['detail']} {mic_part}{extra}")
        listening_other = bool(status.get("listening") or status.get("transcribing"))
        if status.get("test_recording"):
            self._voice_test_button.setText("Stop and transcribe")
            self._voice_test_button.setEnabled(True)
            self._voice_test_status.setText(f"Recording… {status.get('elapsed', 0.0):.1f}s (stops automatically at 30s)")
            set_tone(self._voice_test_status, "falls")
        elif status.get("test_transcribing"):
            self._voice_test_button.setText("Transcribing…")
            self._voice_test_button.setEnabled(False)
            self._voice_test_status.setText("Transcribing locally on this computer…")
            set_tone(self._voice_test_status, "falls")
        else:
            self._voice_test_button.setText("Record test")
            self._voice_test_button.setEnabled(bool(status["ready"]) and not listening_other)
            if not status["ready"]:
                self._voice_test_status.setText("Set the engine and model above, then Save before testing.")
                set_tone(self._voice_test_status, "quiet")
            elif listening_other:
                self._voice_test_status.setText("Stop the main microphone before testing here.")
                set_tone(self._voice_test_status, "quiet")
            elif not self._voice_test_status.text() or self._voice_test_status.text().startswith(("Recording", "Transcribing", "Set the engine", "Stop the main")):
                self._voice_test_status.setText("Ready to record a local test.")
                set_tone(self._voice_test_status, "quiet")

    def _browse_engine(self) -> None:
        start = self._engine_edit.text().strip() or str(app_data_dir())
        path, _ = QFileDialog.getOpenFileName(self, "Choose whisper-cli engine", start, "Executables (*);;All files (*)")
        if path:
            self._engine_edit.setText(path)

    def _browse_model(self) -> None:
        start = self._model_edit.text().strip() or str(app_data_dir() / "models")
        path, _ = QFileDialog.getOpenFileName(self, "Choose a whisper model", start, "Whisper models (*.bin);;All files (*)")
        if path:
            self._model_edit.setText(path)

    def _save_speech(self) -> None:
        self.c.configure_speech(self._engine_edit.text(), self._model_edit.text(), str(self._language_combo.currentData()))
        self._refresh_voice()
        self._voice_test_status.setText("Saved. " + self.c.speech_status()["detail"])
        set_tone(self._voice_test_status, "quiet")

    def _toggle_voice_test(self) -> None:
        status = self.c.speech_status()
        if status.get("test_recording"):
            self.c.stop_speech_test()
        elif status.get("test_transcribing"):
            return
        else:
            if not status["ready"]:
                # Save current fields first if they now resolve.
                self._save_speech()
                status = self.c.speech_status()
                if not status["ready"]:
                    return
            self.c.start_speech_test()
            self._refresh_voice()

    def _on_speech_changed(self) -> None:
        if self._voice_built:
            self._refresh_voice()

    def _on_speech_test_tick(self) -> None:
        if self._voice_built and self._page == "voice":
            self._refresh_voice()

    def _on_speech_test_finished(self, text: str, error: str) -> None:
        if not self._voice_built:
            return
        if error:
            self._voice_test_status.setText("Test failed")
            set_tone(self._voice_test_status, "danger")
            self._voice_test_transcript.setText(error)
            set_tone(self._voice_test_transcript, "danger")
        else:
            self._voice_test_status.setText("Transcribed locally on this computer (not executed).")
            set_tone(self._voice_test_status, "moss")
            self._voice_test_transcript.setText("Transcript: “" + text + "”")
            set_tone(self._voice_test_transcript, "ink")
        self._refresh_voice()

    def _on_notice(self, text: str) -> None:
        if self._voice_built and self._page == "voice":
            self._voice_test_status.setText(text)
            set_tone(self._voice_test_status, "amber")

    # --- AI ------------------------------------------------------------------
    def _build_ai(self) -> QWidget:
        layout, page = self._page_layout()

        card, card_layout = self._section_card("Provider")
        self._provider_combo = AirflowComboBox()
        self._provider_combo.setObjectName("settings_provider_combo")
        for descriptor in PROVIDERS:
            prefix = "Local · " if descriptor.kind == "local" else "Cloud · "
            self._provider_combo.addItem(prefix + descriptor.name, descriptor.id)
        self._provider_combo.currentIndexChanged.connect(self._on_provider_combo_changed)
        card_layout.addWidget(self._provider_combo)
        self._provider_summary = make_label("", 12, 400, "quiet", wrap=True)
        card_layout.addWidget(self._provider_summary)
        card_layout.addWidget(self._divider_holder())

        self._endpoint_label = make_label("Endpoint URL", 12.5, 500, "ink")
        card_layout.addWidget(self._endpoint_label)
        endpoint_row = QHBoxLayout()
        endpoint_row.setSpacing(8)
        self._endpoint_edit = QLineEdit()
        self._endpoint_edit.setObjectName("settings_endpoint_edit")
        self._endpoint_edit.setAccessibleName("Provider endpoint URL")
        self._endpoint_edit.editingFinished.connect(self._apply_endpoint)
        endpoint_row.addWidget(self._endpoint_edit, 1)
        self._endpoint_apply = PillButton("Apply", "ghost")
        self._endpoint_apply.setObjectName("settings_endpoint_apply")
        self._endpoint_apply.clicked.connect(self._apply_endpoint)
        endpoint_row.addWidget(self._endpoint_apply)
        card_layout.addLayout(endpoint_row)
        self._endpoint_hint = make_label("", 11.5, 400, "quiet", wrap=True)
        card_layout.addWidget(self._endpoint_hint)
        self._endpoint_error = make_label("", 11.5, 500, "danger", wrap=True)
        self._endpoint_error.hide()
        card_layout.addWidget(self._endpoint_error)

        self._key_label = make_label("API key", 12.5, 500, "ink")
        card_layout.addWidget(self._key_label)
        key_row = QHBoxLayout()
        key_row.setSpacing(8)
        self._key_edit = QLineEdit()
        self._key_edit.setObjectName("settings_key_edit")
        self._key_edit.setEchoMode(QLineEdit.EchoMode.Password)
        self._key_edit.setAccessibleName("Provider API key")
        self._key_edit.textChanged.connect(self._on_key_changed)
        self._key_edit.editingFinished.connect(self._commit_key_edit)
        key_row.addWidget(self._key_edit, 1)
        self._key_save_button = PillButton("Save key", "ghost")
        self._key_save_button.setObjectName("settings_save_key_button")
        self._key_save_button.clicked.connect(self._save_key)
        key_row.addWidget(self._key_save_button)
        self._key_remove_button = PillButton("Remove", "ghost")
        self._key_remove_button.setObjectName("settings_remove_key_button")
        self._key_remove_button.clicked.connect(self._remove_key)
        key_row.addWidget(self._key_remove_button)
        card_layout.addLayout(key_row)
        self._key_status = make_label("", 11.5, 400, "quiet", wrap=True)
        card_layout.addWidget(self._key_status)
        layout.addWidget(card)

        # Model card
        card, card_layout = self._section_card("Model")
        current_row = QHBoxLayout()
        current_row.setSpacing(8)
        current_row.addWidget(make_label("Selected model", 12.5, 500, "ink"))
        self._current_model_label = make_label("", 12.5, 600, "falls", wrap=True)
        self._current_model_label.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Preferred)
        current_row.addWidget(self._current_model_label, 1)
        card_layout.addLayout(current_row)
        self._missing_label = make_label("", 11.5, 500, "amber", wrap=True)
        self._missing_label.hide()
        card_layout.addWidget(self._missing_label)
        self._keep_missing_button = PillButton("Keep as custom ID", "ghost")
        self._keep_missing_button.clicked.connect(self._keep_missing_model)
        self._keep_missing_button.hide()
        card_layout.addWidget(self._keep_missing_button, 0, Qt.AlignmentFlag.AlignLeft)

        search_row = QHBoxLayout()
        search_row.setSpacing(8)
        self._model_search = QLineEdit()
        self._model_search.setObjectName("settings_model_search")
        self._model_search.setPlaceholderText("Search by label or model ID")
        self._model_search.setAccessibleName("Search models")
        self._model_search.textChanged.connect(self._refresh_model_list)
        search_row.addWidget(self._model_search, 1)
        self._refresh_button = PillButton("Refresh", "ghost")
        self._refresh_button.setObjectName("settings_refresh_button")
        self._refresh_button.clicked.connect(self._refresh_catalog)
        search_row.addWidget(self._refresh_button)
        card_layout.addLayout(search_row)
        self._catalog_status = make_label("", 11.5, 400, "quiet", wrap=True)
        card_layout.addWidget(self._catalog_status)
        self._models_list = QListWidget()
        self._models_list.setObjectName("settings_models_list")
        self._models_list.setWordWrap(True)
        self._models_list.setMinimumHeight(170)
        self._models_list.setMaximumHeight(230)
        self._models_list.currentItemChanged.connect(self._on_model_selected)
        card_layout.addWidget(self._models_list)
        manual_row = QHBoxLayout()
        manual_row.setSpacing(8)
        self._manual_model = QLineEdit()
        self._manual_model.setObjectName("settings_manual_model")
        self._manual_model.setPlaceholderText("Or enter an exact model ID")
        self._manual_model.setAccessibleName("Manual model ID")
        self._manual_model.returnPressed.connect(self._use_manual_model)
        manual_row.addWidget(self._manual_model, 1)
        self._manual_button = PillButton("Use model", "ghost")
        self._manual_button.setObjectName("settings_use_manual_model")
        self._manual_button.clicked.connect(self._use_manual_model)
        manual_row.addWidget(self._manual_button)
        card_layout.addLayout(manual_row)
        self._manual_error = make_label("", 11.5, 500, "amber", wrap=True)
        self._manual_error.hide()
        card_layout.addWidget(self._manual_error)
        layout.addWidget(card)

        # Test card
        card, card_layout = self._section_card("Connection test")
        test_row = QHBoxLayout()
        test_row.setSpacing(10)
        self._test_status = make_label("", 12.5, 500, "ink", wrap=True)
        self._test_status.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Preferred)
        test_row.addWidget(self._test_status, 1)
        self._test_button = PillButton("Test connection", "primary")
        self._test_button.setObjectName("settings_test_button")
        self._test_button.clicked.connect(self._test_connection)
        test_row.addWidget(self._test_button, 0, Qt.AlignmentFlag.AlignTop)
        card_layout.addLayout(test_row)
        self._test_detail = make_label("", 11.5, 400, "quiet", wrap=True, selectable=True)
        card_layout.addWidget(self._test_detail)
        self._tokens_label = make_label("", 11.5, 400, "quiet")
        card_layout.addWidget(self._tokens_label)
        layout.addWidget(card)

        note = Card(radius=14)
        note_layout = QVBoxLayout(note)
        note_layout.setContentsMargins(14, 11, 14, 11)
        note_layout.addWidget(
            make_label(
                "Local model sends prompts only to the loopback endpoint on this computer. Cloud providers receive the task text "
                "and screen context shown to the agent. Keys are saved only when you press Save key, and never written to "
                "preferences files. Windwake never switches provider or model automatically on failure. Model changes apply "
                "to the next task; a running task keeps the model it started with.",
                11.5,
                400,
                "quiet",
                wrap=True,
            )
        )
        layout.addWidget(note)
        layout.addStretch(1)
        self._ai_built = True
        return page

    def _populate_ai(self) -> None:
        if not self._ai_built:
            return
        pid = self.c.provider_id()
        self._updating_ai = True
        try:
            index = self._provider_combo.findData(pid)
            if index >= 0:
                self._provider_combo.setCurrentIndex(index)
            descriptor = provider_descriptor(pid)
            self._provider_summary.setText(descriptor.summary)
            self._endpoint_edit.setText(self.c.provider_endpoint(pid))
            self._endpoint_edit.setReadOnly(descriptor.fixed_base_url)
            self._endpoint_apply.setVisible(not descriptor.fixed_base_url)
            if descriptor.id == OPENCODE_GO:
                hint = "Fixed trusted endpoint: https://opencode.ai/inference/go (OpenCode Go)."
            elif descriptor.id == OPENCODE_CONSOLE:
                hint = "Fixed trusted endpoint: https://opencode.ai/inference (OpenCode Console)."
            elif descriptor.id == LOCAL:
                hint = "Loopback only: http://127.0.0.1:11434/v1 for Ollama, or another http(s) URL on localhost / 127.0.0.1 / ::1."
            else:
                hint = "Must be an https:// OpenAI-compatible base URL, ending in /v1 for most providers."
            self._endpoint_hint.setText(hint)
            self._endpoint_error.hide()
            self._key_label.setText(descriptor.key_label + ("" if descriptor.requires_key else " (optional)"))
            self._key_edit.setPlaceholderText("Paste key" if descriptor.requires_key else "No key needed")
            key = self.c.key_for(pid)
            self._key_edit.setText(key)
            self._key_edit.setEchoMode(QLineEdit.EchoMode.Password)
            self._model_search.clear()
            self._manual_model.clear()
            self._manual_error.hide()
            self._custom_kept = None
        finally:
            self._updating_ai = False
        self._refresh_ai_dynamic()
        self._refresh_model_list()

    def _refresh_ai_dynamic(self) -> None:
        if not self._ai_built:
            return
        pid = self.c.provider_id()
        descriptor = provider_descriptor(pid)
        if self._provider_combo.currentData() != pid:
            self._updating_ai = True
            index = self._provider_combo.findData(pid)
            if index >= 0:
                self._provider_combo.setCurrentIndex(index)
            self._updating_ai = False
        self._provider_summary.setText(descriptor.summary)
        selected = self.c.selected_model_id(pid)
        self._current_model_label.setText(selected if selected else "No model selected")
        set_tone(self._current_model_label, "falls" if selected else "quiet")

        missing = self.c.missing_model_id(pid)
        if missing and missing != self._custom_kept:
            self._missing_label.setText(
                f"Previously selected model “{missing}” is missing from the loaded catalog. Choose another model or keep it as an unverified custom ID."
            )
            self._missing_label.show()
            self._keep_missing_button.show()
        elif missing and missing == self._custom_kept:
            self._missing_label.setText(f"Keeping “{missing}” as an unverified custom model ID.")
            self._missing_label.show()
            self._keep_missing_button.hide()
        else:
            self._missing_label.hide()
            self._keep_missing_button.hide()

        # Key status
        status = self.c.key_status(pid)
        keyring = self.c.keyring_backend_name() if self.c.keyring_available() else ""
        if status == "saved":
            text = f"Saved in {keyring}. Press Remove to delete it." if keyring else "Saved."
        elif status == "session":
            text = f"In use for this session. Press Save key to store it in {keyring}." if keyring else "In use until Windwake quits (no system keyring available)."
        elif status == "env":
            text = "Loaded from an environment variable for this session."
        elif status == "not_required":
            text = "No key needed for a local endpoint."
        else:
            text = "No key saved." if descriptor.requires_key else "Optional for a local endpoint."
        key_text = self._key_edit.text().strip()
        if key_text and self._key_edit.hasFocus():
            text = "Press Save key to keep it" + (f" in {keyring}." if keyring else " for this session.")
        self._key_status.setText(text)
        tone_name = "moss" if status == "saved" else ("quiet" if status in ("not_required", "missing") else "amber")
        if key_text and not self._key_edit.hasFocus() and status != "saved":
            tone_name = "amber"
        set_tone(self._key_status, tone_name)
        key_any = bool(key_text) or status in ("saved", "session", "env")
        self._key_save_button.setEnabled(bool(key_text.strip()))
        self._key_remove_button.setEnabled(key_any)

        # Catalog status
        busy = self.c.catalog_is_busy(pid)
        error = self.c.catalog_error(pid)
        snapshot = self.c.provider_snapshot(pid)
        self._refresh_button.setEnabled(not busy)
        self._refresh_button.setText("Loading…" if busy else "Refresh")
        if busy:
            self._catalog_status.setText("Loading models from the provider…")
            set_tone(self._catalog_status, "quiet")
        elif error:
            self._catalog_status.setText(error)
            set_tone(self._catalog_status, "amber")
        elif snapshot is not None:
            stamp = datetime.fromtimestamp(snapshot.fetched_at).strftime("%H:%M")
            text = f"Cached catalog · {len(snapshot.models)} compatible models · updated {stamp}"
            if snapshot.is_stale():
                text += " · stale (refresh for current models)"
            self._catalog_status.setText(text)
            set_tone(self._catalog_status, "amber" if snapshot.is_stale() else "quiet")
        else:
            self._catalog_status.setText("No catalog loaded yet. Press Refresh to fetch models, or enter a model ID manually.")
            set_tone(self._catalog_status, "quiet")

        # Test status
        testing = self.c.test_is_busy(pid)
        result = self.c.test_result(pid)
        self._test_button.setEnabled(not testing)
        self._test_button.setText("Testing…" if testing else "Test connection")
        if testing:
            self._test_status.setText("Testing connection…")
            set_tone(self._test_status, "falls")
            self._test_detail.setText("Sends one small made-up JSON reply request to check auth and format.")
        elif result is not None:
            self._test_status.setText(result.summary)
            set_tone(self._test_status, "moss" if result.ok else "amber")
            self._test_detail.setText(result.detail if result.detail and result.detail != result.summary else "")
        else:
            self._test_status.setText("Not tested yet")
            set_tone(self._test_status, "quiet")
            self._test_detail.setText(
                "Sends one small made-up TextEdit-style JSON request to check auth and action format. May use plan allowance or credits."
            )
        self._tokens_label.setText(f"Tokens this session: {self.c.tokens_session()}")

    def _refresh_model_list(self) -> None:
        if not self._ai_built:
            return
        pid = self.c.provider_id()
        query = self._model_search.text()
        snapshot = self.c.provider_snapshot(pid)
        selected = self.c.selected_model_id(pid)
        self._models_list.blockSignals(True)
        try:
            self._models_list.clear()
            if snapshot is None:
                item = QListWidgetItem(
                    "Loading models…" if self.c.catalog_is_busy(pid) else "No compatible models loaded. Refresh or enter a custom ID."
                )
                item.setFlags(Qt.ItemFlag.NoItemFlags)
                self._models_list.addItem(item)
            else:
                matches = [m for m in snapshot.models if m.matches(query)]
                if not matches:
                    text = f"No models match “{query}”." if query.strip() else "No compatible models in the catalog. Enter a custom model ID below."
                    item = QListWidgetItem(text)
                    item.setFlags(Qt.ItemFlag.NoItemFlags)
                    self._models_list.addItem(item)
                else:
                    selected_row = -1
                    for row, model in enumerate(matches):
                        parts = [model.display_name]
                        if model.display_name != model.id:
                            parts.append(model.id)
                        suffix = []
                        if model.owned_by:
                            suffix.append(model.owned_by)
                        if model.capabilities.context_window:
                            suffix.append(f"{model.capabilities.context_window:,} ctx")
                        text = "  —  ".join(parts)
                        if suffix:
                            text += "  ·  " + " · ".join(suffix)
                        if model.id == selected:
                            text = "✓  " + text
                            selected_row = row
                        item = QListWidgetItem(text)
                        item.setData(Qt.ItemDataRole.UserRole, model.id)
                        item.setToolTip(model.id)
                        self._models_list.addItem(item)
                    if selected_row >= 0:
                        self._models_list.setCurrentRow(selected_row)
        finally:
            self._models_list.blockSignals(False)

    def _on_provider_combo_changed(self, index: int) -> None:
        if self._updating_ai:
            return
        pid = self._provider_combo.itemData(index)
        if isinstance(pid, str) and pid != self.c.provider_id():
            self.c.set_provider(pid)
            self._populate_ai()

    def _apply_endpoint(self) -> None:
        if self._updating_ai or not self._ai_built:
            return
        pid = self.c.provider_id()
        descriptor = provider_descriptor(pid)
        if descriptor.fixed_base_url:
            return
        url = self._endpoint_edit.text().strip()
        if url == self.c.provider_endpoint(pid) and not self._endpoint_error.isVisible():
            return
        try:
            self.c.set_provider_endpoint(pid, url)
        except ProviderError as exc:
            self._endpoint_error.setText(exc.message)
            self._endpoint_error.show()
            return
        self._updating_ai = True
        try:
            self._endpoint_edit.setText(self.c.provider_endpoint(pid))
        finally:
            self._updating_ai = False
        self._endpoint_error.hide()
        self._custom_kept = None
        self._refresh_ai_dynamic()
        self._refresh_model_list()

    def _on_key_changed(self, _text: str) -> None:
        if self._updating_ai or not self._ai_built:
            return
        keyring = self.c.keyring_backend_name() if self.c.keyring_available() else ""
        if self._key_edit.text().strip():
            self._key_status.setText("Press Save key to keep it" + (f" in {keyring}." if keyring else " for this session."))
            set_tone(self._key_status, "amber")
            self._key_save_button.setEnabled(True)
            self._key_remove_button.setEnabled(True)
        else:
            self._key_status.setText("No key entered.")
            set_tone(self._key_status, "quiet")
            self._key_save_button.setEnabled(False)

    def _commit_key_edit(self) -> None:
        if self._updating_ai or not self._ai_built:
            return
        pid = self.c.provider_id()
        text = self._key_edit.text().strip()
        current = self.c.key_for(pid)
        if text != current:
            self.c.set_session_key(pid, text)
            self._refresh_ai_dynamic()

    def _save_key(self) -> None:
        if not self._ai_built:
            return
        pid = self.c.provider_id()
        key = self._key_edit.text().strip()
        try:
            saved = self.c.save_provider_key(pid, key)
        except ProviderError as exc:
            self._endpoint_error.setText(exc.message)
            self._endpoint_error.show()
            return
        self._refresh_ai_dynamic()
        if saved:
            self._key_status.setText(f"Saved in {self.c.keyring_backend_name()}. Press Remove to delete it.")
            set_tone(self._key_status, "moss")
        else:
            self._key_status.setText("No system keyring is available; the key is kept in memory until Windwake quits.")
            set_tone(self._key_status, "amber")

    def _remove_key(self) -> None:
        if not self._ai_built:
            return
        pid = self.c.provider_id()
        self._updating_ai = True
        try:
            self._key_edit.clear()
        finally:
            self._updating_ai = False
        self.c.remove_provider_key(pid)
        self._refresh_ai_dynamic()

    def _refresh_catalog(self) -> None:
        if not self._ai_built:
            return
        self._commit_key_edit()
        self.c.refresh_catalog_async(self.c.provider_id())
        self._refresh_ai_dynamic()

    def _on_model_selected(self, current: Optional[QListWidgetItem], _previous=None) -> None:
        if self._updating_ai or current is None:
            return
        model_id = current.data(Qt.ItemDataRole.UserRole)
        if not isinstance(model_id, str) or not model_id:
            return
        pid = self.c.provider_id()
        if model_id == self.c.selected_model_id(pid):
            return
        try:
            self.c.select_provider_model(pid, model_id)
        except ProviderError as exc:
            self._manual_error.setText(exc.message)
            self._manual_error.show()
            return
        self._custom_kept = None
        self._manual_error.hide()
        QTimer.singleShot(0, self._refresh_model_list)

    def _keep_missing_model(self) -> None:
        pid = self.c.provider_id()
        missing = self.c.missing_model_id(pid)
        if missing:
            self._custom_kept = missing
            self._refresh_ai_dynamic()

    def _use_manual_model(self) -> None:
        if not self._ai_built:
            return
        pid = self.c.provider_id()
        text = self._manual_model.text().strip()
        if not text:
            self._manual_error.setText("Enter a model ID first.")
            self._manual_error.show()
            return
        try:
            self.c.select_provider_model(pid, text)
        except ProviderError as exc:
            self._manual_error.setText(exc.message)
            self._manual_error.show()
            return
        self._manual_model.clear()
        self._manual_error.hide()
        self._custom_kept = text
        self._refresh_ai_dynamic()
        self._refresh_model_list()

    def _test_connection(self) -> None:
        if not self._ai_built:
            return
        self._commit_key_edit()
        self.c.test_connection_async(self.c.provider_id())
        self._refresh_ai_dynamic()

    def _on_provider_changed(self, pid: str) -> None:
        if not self._ai_built or self._page != "ai":
            return
        if self._updating_ai:
            return
        if pid == self.c.provider_id():
            if self._provider_combo.currentData() != self.c.provider_id():
                self._populate_ai()
            else:
                # Keep typed text if the user is mid-edit; otherwise refresh statuses.
                self._refresh_ai_dynamic()
        elif not pid:
            self._populate_ai()

    def _on_catalog_changed(self, pid: str) -> None:
        if self._ai_built and pid == self.c.provider_id():
            self._refresh_ai_dynamic()
            self._refresh_model_list()

    def _on_catalog_busy(self, pid: str, busy: bool) -> None:
        if self._ai_built and pid == self.c.provider_id():
            self._refresh_ai_dynamic()
            if not busy:
                self._refresh_model_list()

    def _on_test_changed(self, pid: str) -> None:
        if self._ai_built and pid == self.c.provider_id():
            self._refresh_ai_dynamic()

    def _on_tokens_changed(self) -> None:
        if self._ai_built:
            self._tokens_label.setText(f"Tokens this session: {self.c.tokens_session()}")

    # --- Permissions ---------------------------------------------------------
    def _build_permissions(self) -> QWidget:
        layout, page = self._page_layout()
        card, card_layout = self._section_card("Approvals", "Hard rules in code always refuse password fields, password managers, terminals, system settings and non-https public addresses.")
        row, self._everyday_switch = self._toggle_row(
            "Ask before each new app or site",
            "When off, Windwake uses the apps and pages your request needs without asking for each ordinary step.",
            self.c.prefs.approvals_everyday,
            self._on_everyday_toggled,
            object_name="settings_everyday_switch",
        )
        card_layout.addWidget(row)
        card_layout.addWidget(self._divider_holder())
        row2, self._serious_switch = self._toggle_row(
            "Ask before something serious",
            "Before paying, and before sending, deleting or running something you did not ask for.",
            self.c.approvals().serious or self.c.prefs.approvals_everyday,
            self._on_serious_toggled,
            object_name="settings_serious_switch",
        )
        card_layout.addWidget(row2)
        layout.addWidget(card)

        header_card, header_layout = self._section_card("Capabilities")
        check_row = QHBoxLayout()
        check_row.setContentsMargins(0, 0, 0, 0)
        self._caps_updated_label = make_label("", 11.5, 400, "quiet")
        check_row.addWidget(self._caps_updated_label, 0, Qt.AlignmentFlag.AlignVCenter)
        check_row.addStretch(1)
        check_button = PillButton("Check again", "ghost")
        check_button.setObjectName("settings_check_capabilities")
        check_button.clicked.connect(self._check_capabilities)
        check_row.addWidget(check_button)
        header_layout.addLayout(check_row)
        self._caps_layout = QVBoxLayout()
        self._caps_layout.setContentsMargins(0, 0, 0, 0)
        self._caps_layout.setSpacing(10)
        header_layout.addLayout(self._caps_layout)
        layout.addWidget(header_card)

        note = Card(radius=14)
        note_layout = QVBoxLayout(note)
        note_layout.setContentsMargins(14, 11, 14, 11)
        note_layout.addWidget(
            make_label(
                "No background collection: Windwake reads the front window's accessibility tree only while a task is running, "
                "never takes screenshots or records audio/video in the background, and does not run a background watcher. "
                "The microphone runs only while you explicitly listen.",
                11.5,
                400,
                "quiet",
                wrap=True,
            )
        )
        layout.addWidget(note)
        layout.addStretch(1)
        self._perms_built = True
        return page

    def _refresh_permissions(self) -> None:
        if not self._perms_built:
            return
        self._updating_perms = True
        try:
            everyday = self.c.prefs.approvals_everyday
            self._everyday_switch.setChecked(everyday)
            self._serious_switch.setChecked(everyday or self.c.prefs.approvals_serious)
            self._serious_switch.setEnabled(not everyday)
        finally:
            self._updating_perms = False
        self._rebuild_capability_rows()

    def _rebuild_capability_rows(self) -> None:
        if not self._perms_built:
            return
        while self._caps_layout.count():
            item = self._caps_layout.takeAt(0)
            widget = item.widget()
            if widget is not None:
                widget.setParent(None)
                widget.deleteLater()
        caps = self.c.capabilities()
        if not caps:
            self._caps_layout.addWidget(make_label("Checking capabilities…", 12, 400, "quiet"))
            self._caps_updated_label.setText("")
            return
        self._caps_updated_label.setText(f"Checked at {datetime.now().strftime('%H:%M:%S')}")
        for index, cap in enumerate(caps):
            if index > 0:
                self._caps_layout.addWidget(Divider())
            block = QWidget()
            block_layout = QVBoxLayout(block)
            block_layout.setContentsMargins(0, 2, 0, 2)
            block_layout.setSpacing(3)
            top = QHBoxLayout()
            top.setContentsMargins(0, 0, 0, 0)
            top.setSpacing(8)
            top.addWidget(make_label(cap.title, 13, 500, "ink", wrap=True), 1)
            status_text = {"ready": "Ready", "limited": "Limited", "needs_permission": "Needs permission", "unavailable": "Unavailable"}.get(cap.status, cap.status)
            status_tone = {"ready": "moss", "limited": "amber", "needs_permission": "amber", "unavailable": "danger"}.get(cap.status, "quiet")
            top.addWidget(make_label(status_text, 11, 700, status_tone), 0, Qt.AlignmentFlag.AlignTop)
            block_layout.addLayout(top)
            if cap.backend:
                block_layout.addWidget(make_label(cap.backend, 11, 500, "quiet", wrap=True))
            block_layout.addWidget(make_label(cap.detail, 12, 400, "quiet", wrap=True, selectable=True))
            if cap.remediation:
                block_layout.addWidget(make_label(cap.remediation, 11.5, 500, "amber", wrap=True, selectable=True))
            self._caps_layout.addWidget(block)

    def _on_everyday_toggled(self, checked: bool) -> None:
        if self._updating_perms:
            return
        self.c.set_approvals(everyday=checked)
        self._refresh_permissions()

    def _on_serious_toggled(self, checked: bool) -> None:
        if self._updating_perms:
            return
        self.c.set_approvals(serious=checked)

    def _check_capabilities(self) -> None:
        self._caps_updated_label.setText("Checking…")
        self.c.refresh_capabilities_async()

    # --- Controller signal handlers -----------------------------------------
    def _on_prefs_changed(self) -> None:
        if self._page == "general":
            self._refresh_general()
        elif self._page == "permissions":
            self._refresh_permissions()

    def _on_speech_changed(self) -> None:
        if self._page == "voice":
            self._refresh_voice()

    def _on_capabilities_changed(self) -> None:
        if self._page == "permissions":
            self._rebuild_capability_rows()

    def _on_hotkey_status_changed(self) -> None:
        if self._general_built:
            self._hotkey_status_label.setText(self.c.hotkey_status_text())

    # --- Window behavior -----------------------------------------------------
    def showEvent(self, event) -> None:  # noqa: N802
        super().showEvent(event)
        self.select_page(self._page)
        self.raise_()
        self.activateWindow()

    def closeEvent(self, event) -> None:  # noqa: N802
        status = self.c.speech_status()
        if status.get("test_recording"):
            self.c.stop_speech_test()
        elif status.get("test_transcribing"):
            self.c.cancel_speech_test()
        super().closeEvent(event)
