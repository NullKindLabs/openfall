"""Compact floating Windwake bar (Ctrl+Alt+Space) over other apps."""

from __future__ import annotations

from typing import Optional

from PySide6.QtCore import QPoint, QRectF, QSize, Qt, QTimer, Signal
from PySide6.QtGui import QColor, QCursor, QKeySequence, QLinearGradient, QPainter, QPainterPath, QPen, QShortcut
from PySide6.QtWidgets import (
    QApplication,
    QFrame,
    QGraphicsDropShadowEffect,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QSizePolicy,
    QStackedWidget,
    QVBoxLayout,
    QWidget,
)

from ..core.task_phase import TaskPhase
from .controller import AppController
from .task_views import AgentCardView
from .theme import qcolor, rgba, theme
from .widgets import (
    AirflowProgressLine,
    AirflowRibbon,
    Divider,
    IconButton,
    MicButton,
    PillButton,
    StateBadge,
    WindwakeIconWidget,
    make_label,
    set_tone,
)


class BarCard(QFrame):
    def paintEvent(self, event) -> None:  # noqa: N802
        painter = QPainter(self)
        try:
            painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
            p = theme().palette
            rect = QRectF(self.rect()).adjusted(0.5, 0.5, -0.5, -0.5)
            path = QPainterPath()
            path.addRoundedRect(rect, 24, 24)
            fill = QColor(p.surface_strong if not p.is_dark else "#10243D")
            fill.setAlpha(248)
            painter.fillPath(path, fill)
            # Very restrained fading top sheen inside the card (no hard seam).
            top_glow = QColor(p.falls)
            top_glow.setAlphaF(0.10 if p.is_dark else 0.06)
            sheen = QLinearGradient(0, 0, 0, 56)
            sheen.setColorAt(0.0, top_glow)
            sheen.setColorAt(1.0, QColor(top_glow.red(), top_glow.green(), top_glow.blue(), 0))
            painter.save()
            painter.setClipPath(path)
            painter.fillRect(QRectF(0, 0, self.width(), 56), sheen)
            painter.restore()
            border = QColor("#A6D4FF" if p.is_dark else "#244669")
            border.setAlphaF(0.22)
            painter.setPen(QPen(border, 1.0))
            painter.setBrush(Qt.BrushStyle.NoBrush)
            painter.drawPath(path)
        finally:
            painter.end()


class BarPrompt(QLineEdit):
    def __init__(self, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.setProperty("flat", True)
        self.setFont(theme().font(20, 500, "sans"))
        self.setPlaceholderText("")
        self.setAlignment(Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignVCenter)
        self.setAccessibleName("Request")
        self.setAccessibleDescription("What should I do?")
        self.setMinimumHeight(40)
        self._placeholder = QLabel("What should I do?", self)
        self._placeholder.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        self._placeholder.setAlignment(Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignVCenter)
        self.textChanged.connect(self._sync_placeholder)
        theme().changed.connect(self._restyle)
        self._restyle()

    def _restyle(self) -> None:
        self.setFont(theme().font(20, 500, "sans"))
        self._placeholder.setFont(theme().font(20, 500, "sans"))
        self._placeholder.setStyleSheet(f"color: {rgba(theme().palette.quiet, 0.80)}; background: transparent;")
        self._placeholder.setGeometry(self.rect())
        self._sync_placeholder(self.text())

    def _sync_placeholder(self, text: str) -> None:
        self._placeholder.setVisible(not text)
        self._placeholder.setGeometry(self.rect())

    def resizeEvent(self, event) -> None:  # noqa: N802
        super().resizeEvent(event)
        self._placeholder.setGeometry(self.rect())

    def showEvent(self, event) -> None:  # noqa: N802
        super().showEvent(event)
        self._sync_placeholder(self.text())


class DragHeader(QWidget):
    def __init__(self, window: "QuickBarWindow", parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._window = window
        self._drag_offset: Optional[QPoint] = None
        self.setCursor(Qt.CursorShape.SizeAllCursor)
        self.setFixedHeight(24)

    def mousePressEvent(self, event) -> None:  # noqa: N802
        if event.button() == Qt.MouseButton.LeftButton:
            self._drag_offset = event.globalPosition().toPoint() - self._window.frameGeometry().topLeft()
            event.accept()
        else:
            super().mousePressEvent(event)

    def mouseMoveEvent(self, event) -> None:  # noqa: N802
        if self._drag_offset is not None and event.buttons() & Qt.MouseButton.LeftButton:
            self._window.move(event.globalPosition().toPoint() - self._drag_offset)
            event.accept()

    def mouseReleaseEvent(self, event) -> None:  # noqa: N802
        self._drag_offset = None
        super().mouseReleaseEvent(event)


class QuickBarWindow(QWidget):
    openSettingsRequested = Signal(str)
    closedByUser = Signal()

    def __init__(self, controller: AppController, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.c = controller
        self._notice_text = ""
        self._notice_timer = QTimer(self)
        self._notice_timer.setSingleShot(True)
        self._notice_timer.timeout.connect(self._clear_notice)
        self._observation = ""
        self._question_focused: Optional[str] = None

        self.setWindowTitle("Windwake")
        self.setWindowFlags(
            Qt.WindowType.Tool
            | Qt.WindowType.FramelessWindowHint
            | Qt.WindowType.WindowStaysOnTopHint
        )
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WidgetAttribute.WA_QuitOnClose, False)

        outer = QVBoxLayout(self)
        outer.setContentsMargins(18, 14, 18, 16)
        outer.setSpacing(0)
        self._card = BarCard(self)
        shadow = QGraphicsDropShadowEffect(self._card)
        shadow.setBlurRadius(34)
        shadow.setOffset(0, 8)
        shadow.setColor(QColor(0, 0, 0, 110))
        self._card.setGraphicsEffect(shadow)
        outer.addWidget(self._card)

        card_layout = QVBoxLayout(self._card)
        card_layout.setContentsMargins(18, 11, 14, 10)
        card_layout.setSpacing(6)

        self._header = DragHeader(self, self._card)
        header_layout = QHBoxLayout(self._header)
        header_layout.setContentsMargins(0, 0, 0, 0)
        header_layout.setSpacing(7)
        header_layout.addWidget(WindwakeIconWidget(19))
        header_layout.addWidget(make_label("Windwake", 12.5, 600, "ink"))
        header_layout.addStretch(1)
        self._badge = StateBadge(shows_source=True)
        header_layout.addWidget(self._badge)
        self._close_button = IconButton("x", "Close the bar (Esc)", 26)
        self._close_button.clicked.connect(self._close_by_button)
        header_layout.addWidget(self._close_button)
        card_layout.addWidget(self._header)

        self._ribbon = AirflowRibbon(38, compact=True)
        self._ribbon.hide()
        card_layout.addWidget(self._ribbon)
        self._progress = AirflowProgressLine(3)
        self._progress.hide()
        card_layout.addWidget(self._progress)

        self._page_index = 0
        self._page_container = QWidget()
        self._page_layout = QVBoxLayout(self._page_container)
        self._page_layout.setContentsMargins(0, 0, 0, 0)
        self._page_layout.setSpacing(0)
        self._prompt_page = self._build_prompt_page()
        self._task_page = self._build_task_page()
        self._page_layout.addWidget(self._prompt_page)
        self._page_layout.addWidget(self._task_page)
        self._task_page.hide()
        card_layout.addWidget(self._page_container)

        card_layout.addWidget(Divider())
        footer_row = QHBoxLayout()
        footer_row.setContentsMargins(2, 2, 2, 0)
        footer_row.setSpacing(8)
        self._ai_button = PillButton("AI · Not set up", "quiet")
        self._ai_button.clicked.connect(lambda: self.openSettingsRequested.emit("ai"))
        footer_row.addWidget(self._ai_button)
        footer_row.addWidget(make_label("·", 11, 400, "quiet"))
        self._speech_button = PillButton("Speech · Not set up", "quiet")
        self._speech_button.clicked.connect(lambda: self.openSettingsRequested.emit("voice"))
        footer_row.addWidget(self._speech_button)
        footer_row.addStretch(1)
        self._hotkey_label = make_label("Ctrl+Alt+Space", 10.5, 500, "quiet", family="mono")
        footer_row.addWidget(self._hotkey_label)
        self._esc_label = make_label("Esc to stop", 11, 500, "quiet")
        self._esc_label.hide()
        footer_row.addWidget(self._esc_label)
        card_layout.addLayout(footer_row)

        self.setFixedWidth(580)
        self._shortcut_settings = QShortcut(QKeySequence("Ctrl+,"), self)
        self._shortcut_settings.setContext(Qt.ShortcutContext.WindowShortcut)
        self._shortcut_settings.activated.connect(lambda: self.openSettingsRequested.emit(""))

        self.c.snapshotChanged.connect(self._on_snapshot)
        self.c.speechChanged.connect(self._on_speech_changed)
        self.c.speechPreview.connect(self._on_speech_preview)
        self.c.providerChanged.connect(lambda _pid: self._refresh_footer())
        self.c.catalogChanged.connect(lambda _pid: self._refresh_footer())
        self.c.prefsChanged.connect(self._refresh_footer)
        self.c.notice.connect(self._on_notice)
        self.c.speechNotice.connect(self._on_notice)
        self.c.observationStatusChanged.connect(self._on_observation_status)
        self.c.historyChanged.connect(lambda: None)
        theme().changed.connect(self._on_theme_changed)
        self._refresh_footer()
        self._on_snapshot(self.c.snapshot())
        self.adjustSize()

    # --- Pages ---------------------------------------------------------------
    def _build_prompt_page(self) -> QWidget:
        page = QWidget()
        layout = QVBoxLayout(page)
        layout.setContentsMargins(2, 0, 0, 0)
        layout.setSpacing(4)
        row = QHBoxLayout()
        row.setContentsMargins(0, 0, 0, 0)
        row.setSpacing(8)
        self._prompt = BarPrompt()
        self._prompt.textEdited.connect(self._on_prompt_edited)
        self._prompt.returnPressed.connect(self._submit_prompt)
        row.addWidget(self._prompt, 1)
        self._run_button = PillButton("Run  ↵", "primary")
        self._run_button.clicked.connect(self._submit_prompt)
        self._run_button.hide()
        row.addWidget(self._run_button)
        self._mic_button = MicButton(34)
        self._mic_button.clicked.connect(self._toggle_mic)
        row.addWidget(self._mic_button)
        layout.addLayout(row)
        self._hint = make_label("", 11.5, 400, "quiet", wrap=True)
        layout.addWidget(self._hint)
        return page

    def _build_task_page(self) -> QWidget:
        page = QWidget()
        layout = QVBoxLayout(page)
        layout.setContentsMargins(2, 0, 0, 0)
        layout.setSpacing(0)
        self._card_view = AgentCardView(compact=True)
        self._card_view.approve.connect(self.c.respond_approval)
        self._card_view.answer.connect(self.c.answer_question)
        self._card_view.stop.connect(lambda: self.c.stop_task("Stopped."))
        self._card_view.pause.connect(self.c.pause_task)
        self._card_view.resume.connect(self.c.resume_task)
        self._card_view.newRequest.connect(self.c.clear_task)
        layout.addWidget(self._card_view)
        return page

    # --- Show / hide ---------------------------------------------------------
    def _position(self) -> None:
        app = QApplication.instance()
        if app is None:
            return
        screen = None
        try:
            screen = QApplication.screenAt(QCursor.pos()) or QApplication.primaryScreen()
        except Exception:
            screen = QApplication.primaryScreen()
        if screen is None:
            return
        geo = screen.availableGeometry()
        width = min(580, max(420, geo.width() - 48))
        self.setFixedWidth(width)
        self.adjustSize()
        x = geo.x() + (geo.width() - self.width()) // 2
        y = geo.y() + int(geo.height() * 0.16)
        self.move(x, y)

    def show_bar(self) -> None:
        self._position()
        self.show()
        self.raise_()
        self.activateWindow()
        self._focus_current()

    def _show_page(self, index: int) -> None:
        if self._page_index == index and self._prompt_page.isVisible() == (index == 0):
            return
        self._page_index = index
        self._prompt_page.setVisible(index == 0)
        self._task_page.setVisible(index == 1)
        self._page_layout.invalidate()
        self._page_container.updateGeometry()

    def _focus_current(self) -> None:
        if self._page_index == 0:
            self._prompt.setFocus()
        else:
            snap = self.c.snapshot()
            if snap.question:
                self._card_view.focus_answer()
            elif snap.approval is not None:
                self._card_view.focus_approval()

    def toggle(self) -> None:
        if self.isVisible():
            self.hide()
        else:
            self.c.refresh_history_async()
            self.show_bar()

    def _close_by_button(self) -> None:
        self.hide()
        self.closedByUser.emit()

    def _refresh_size(self) -> None:
        self._page_layout.activate()
        self._page_container.updateGeometry()
        self._card.layout().activate()
        self.adjustSize()

    # --- Prompt actions ------------------------------------------------------
    def _on_prompt_edited(self, _text: str) -> None:
        self.c.cancel_pending_speech()
        self._clear_notice()
        self._refresh_prompt_state()

    def _submit_prompt(self) -> None:
        text = self._prompt.text().strip()
        if not text or self.c.snapshot().is_active:
            return
        self.c.cancel_pending_speech()
        if self.c.submit_request(text):
            self._prompt.clear()
        self._refresh_prompt_state()

    def _toggle_mic(self) -> None:
        if self.c._listening:
            self.c.stop_listening()
        else:
            self.c.start_listening()
        self._refresh_prompt_state()

    def _refresh_footer(self) -> None:
        ai_text = "AI · " + self.c.provider_summary()
        speech_text = "Speech · " + self.c.speech_label()
        if len(ai_text) > 28:
            ai_text = ai_text[:27].rstrip() + "…"
        if len(speech_text) > 24:
            speech_text = speech_text[:23].rstrip() + "…"
        self._ai_button.setText(ai_text)
        self._ai_button.setToolTip("Open AI provider and model settings · " + self.c.provider_summary())
        self._speech_button.setText(speech_text)
        self._speech_button.setToolTip("Open local speech settings")
        snap = self.c.snapshot()
        active = snap.is_active or bool(self._prompt.text().strip()) or self.c._listening or self.c._transcribing
        self._hotkey_label.setVisible(self.c.hotkey_enabled() and not active)
        self._esc_label.setVisible(active)

    def _refresh_header_chrome(self) -> None:
        snap = self.c.snapshot()
        status = self.c.speech_status()
        listening = bool(status.get("listening"))
        transcribing = bool(status.get("transcribing"))
        pending = self.c.has_pending_speech_preview()
        if snap.state != "idle":
            self._badge.hide()
            self._ribbon.set_live(False)
            self._ribbon.hide()
            self._progress.set_active(False)
            self._progress.hide()
        else:
            self._badge.show()
            if transcribing:
                self._badge.set_state(TaskPhase.transcribing(), False)
            elif listening:
                self._badge.set_state(TaskPhase.listening(), False)
            elif self._prompt.text().strip():
                self._badge.set_state(TaskPhase.typing(), False)
            else:
                self._badge.set_state(TaskPhase.idle(), False)
            show_ribbon = listening and not transcribing and not pending
            show_progress = transcribing or pending
            self._ribbon.setVisible(show_ribbon)
            self._ribbon.set_live(show_ribbon)
            self._progress.setVisible(show_progress)
            self._progress.set_active(show_progress)
        self._refresh_footer()

    def _refresh_prompt_state(self) -> None:
        status = self.c.speech_status()
        listening = bool(status.get("listening"))
        transcribing = bool(status.get("transcribing"))
        text = self._prompt.text()
        has_draft = bool(text.strip())
        self._mic_button.set_live(listening)
        self._mic_button.setVisible(not has_draft)
        self._mic_button.setEnabled(not transcribing)
        self._run_button.setVisible(has_draft and not transcribing)
        if self._notice_text:
            self._hint.setText(self._notice_text)
            set_tone(self._hint, "amber")
        elif listening:
            self._hint.setText("Listening on this computer · click the microphone or press Esc to stop")
            set_tone(self._hint, "quiet")
        elif transcribing:
            self._hint.setText("Transcribing locally on this computer…")
            set_tone(self._hint, "quiet")
        elif self.c.has_pending_speech_preview():
            self._hint.setText("Starting in a moment · type to edit, or press Esc to cancel")
            set_tone(self._hint, "quiet")
        elif has_draft:
            self._hint.setText("Press Return to run it · Esc clears the request")
            set_tone(self._hint, "quiet")
        else:
            snap = self.c.snapshot()
            if snap.state == "finished" and self._page_index == 0:
                self._hint.setText("Done. What next?")
            elif snap.state == "stopped" and self._page_index == 0:
                self._hint.setText(snap.reason or "Stopped.")
            elif not status["ready"]:
                self._hint.setText("Press Return to run it · local speech is not set up")
            else:
                self._hint.setText("Press Return to run it")
            set_tone(self._hint, "quiet")
        self._refresh_header_chrome()
        self._refresh_size()

    # --- Controller signals --------------------------------------------------
    def _on_snapshot(self, snap) -> None:
        if snap.state == "idle":
            self._show_page(0)
            self._question_focused = None
            self._refresh_prompt_state()
        else:
            self._show_page(1)
            self._card_view.set_snapshot(snap, self.c.privacy_label(), self._observation if snap.is_active else "")
            if snap.question and self._question_focused != snap.question:
                self._question_focused = snap.question
                QTimer.singleShot(50, self._card_view.focus_answer)
            if not snap.question:
                self._question_focused = None
            # Bring the bar up when a task needs the user, even if it was hidden.
            if (snap.approval is not None or snap.question is not None) and not self.isVisible():
                self.show_bar()
            self._refresh_header_chrome()
        self._refresh_size()

    def _on_observation_status(self, text: str) -> None:
        self._observation = text
        snap = self.c.snapshot()
        if self._page_index == 1 and snap.state != "idle":
            self._card_view.set_snapshot(snap, self.c.privacy_label(), text if snap.is_active else "")

    def _on_speech_changed(self) -> None:
        if self._page_index == 0:
            self._refresh_prompt_state()

    def _on_speech_preview(self, text: str) -> None:
        if text:
            if self._page_index != 0:
                return
            self._prompt.setText(text)
            self._prompt.setFocus()
        else:
            if not self.c.has_pending_speech_preview() and self._page_index == 0:
                self._prompt.clear()
        self._refresh_prompt_state()

    def _on_notice(self, text: str) -> None:
        self._notice_text = text
        self._notice_timer.start(5000)
        if self._page_index == 0:
            self._refresh_prompt_state()

    def _clear_notice(self) -> None:
        if self._notice_text:
            self._notice_text = ""
            self._notice_timer.stop()
            if self._page_index == 0:
                self._refresh_prompt_state()

    def _on_theme_changed(self) -> None:
        self._card.update()
        self._refresh_header_chrome()
        self.update()

    # --- Keyboard ------------------------------------------------------------
    def keyPressEvent(self, event) -> None:  # noqa: N802
        if event.key() == Qt.Key.Key_Escape:
            self._handle_escape()
            event.accept()
            return
        super().keyPressEvent(event)

    def _handle_escape(self) -> None:
        snap = self.c.snapshot()
        if snap.is_active:
            self.c.stop_task("Stopped with Esc.")
            return
        if self.c._listening or self.c._transcribing:
            self.c.cancel_listening()
            self._refresh_prompt_state()
            return
        if self._prompt.text().strip():
            self.c.cancel_pending_speech()
            self._prompt.clear()
            self._clear_notice()
            self._refresh_prompt_state()
            return
        self.hide()
        self.closedByUser.emit()
