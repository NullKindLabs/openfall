"""Task card used by the home window and compact bar."""

from __future__ import annotations

from typing import Optional

from PySide6.QtCore import QRectF, Qt, QTimer, Signal
from PySide6.QtGui import QColor, QPainter, QPen
from PySide6.QtWidgets import (
    QApplication,
    QFrame,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QScrollArea,
    QSizePolicy,
    QVBoxLayout,
    QWidget,
)

from ..core.engine import LogEntry, TaskSnapshot
from ..core.task_phase import ApprovalDetails, PhaseKind
from .icons import paint_glyph
from .theme import qcolor, theme
from .widgets import (
    AirflowProgressLine,
    Card,
    PillButton,
    StateBadge,
    make_label,
    set_tone,
)


class LogMark(QWidget):
    def __init__(self, outcome: str, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._outcome = outcome
        self.setFixedSize(16, 16)

    def set_outcome(self, outcome: str) -> None:
        self._outcome = outcome
        self.update()

    def paintEvent(self, event) -> None:  # noqa: N802
        painter = QPainter(self)
        try:
            painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
            p = theme().palette
            rect = QRectF(2, 2, 12, 12)
            if self._outcome == "done":
                paint_glyph(painter, "check", rect, qcolor(p.moss), stroke=1.9)
            elif self._outcome == "failed":
                paint_glyph(painter, "x", rect, qcolor(p.danger), stroke=1.9)
            elif self._outcome == "declined":
                paint_glyph(painter, "x", rect, qcolor(p.amber), stroke=1.9)
            else:
                painter.setPen(Qt.PenStyle.NoPen)
                painter.setBrush(qcolor(p.falls))
                painter.drawEllipse(QRectF(4.5, 4.5, 7, 7))
        finally:
            painter.end()


def _approval_rows(details: ApprovalDetails) -> list[tuple[str, str]]:
    rows: list[tuple[str, str]] = []
    if details.destination:
        key = {
            "Open app": "App",
            "Open web address": "Address",
            "Web search": "Browser",
            "Click control": "Control",
            "Type text": "Field",
            "Type and press Return": "Field",
            "Scroll": "Direction",
        }.get(details.action, "Target")
        rows.append((key, details.destination))
    if details.payload:
        key = {
            "Open web address": "Address",
            "Web search": "Query",
            "Type text": "Text",
            "Type and press Return": "Text",
            "Press key": "Key",
            "Scroll": "Direction",
        }.get(details.action, "Detail")
        rows.append((key, details.payload))
    return rows


class AgentCardView(QWidget):
    approve = Signal(bool)
    answer = Signal(str)
    stop = Signal()
    pause = Signal()
    resume = Signal()
    newRequest = Signal()

    def __init__(self, compact: bool = False, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._compact = compact
        self._snapshot: Optional[TaskSnapshot] = None
        self._log_signature: Optional[tuple] = None
        self._question_text: Optional[str] = None
        self._approval_id: Optional[int] = None
        self._approval_resolved = False
        self._privacy = ""
        self._observation = ""

        layout = QVBoxLayout(self)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(7 if compact else 10)

        # Header row: goal, step count, task controls.
        header = QHBoxLayout()
        header.setContentsMargins(0, 0, 0, 0)
        header.setSpacing(8)
        self._goal = make_label("", 16 if compact else 21, 500, "ink", family="sans", wrap=True)
        self._goal.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Preferred)
        self._goal.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        header.addWidget(self._goal, 1)
        self._steps_label = make_label("", 11.5, 500, "quiet")
        header.addWidget(self._steps_label, 0, Qt.AlignmentFlag.AlignVCenter)
        self._pause_button = PillButton("Pause", "ghost")
        self._pause_button.clicked.connect(self.pause.emit)
        self._resume_button = PillButton("Resume", "primary")
        self._resume_button.clicked.connect(self.resume.emit)
        self._stop_button = PillButton("Stop", "ghost")
        self._stop_button.setToolTip("Stop the task (Esc)")
        self._stop_button.clicked.connect(self.stop.emit)
        self._new_button = PillButton("New request", "ghost")
        self._new_button.clicked.connect(self.newRequest.emit)
        for button in (self._pause_button, self._resume_button, self._stop_button, self._new_button):
            button.setAutoDefault(False)
            header.addWidget(button, 0, Qt.AlignmentFlag.AlignVCenter)
        layout.addLayout(header)

        # Status row: honest state pill + observation status, always left-aligned.
        status_row = QHBoxLayout()
        status_row.setContentsMargins(0, 0, 0, 0)
        status_row.setSpacing(8)
        self._badge = StateBadge(shows_source=True)
        status_row.addWidget(self._badge, 0, Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignVCenter)
        self._observation_label = make_label("", 11.5, 400, "quiet", wrap=True)
        self._observation_label.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Preferred)
        status_row.addWidget(self._observation_label, 1, Qt.AlignmentFlag.AlignVCenter)
        status_row.addStretch(1)
        layout.addLayout(status_row)

        self._progress = AirflowProgressLine(3)
        layout.addWidget(self._progress)

        self._paused_banner = Card(accent="amber", radius=10)
        paused_layout = QHBoxLayout(self._paused_banner)
        paused_layout.setContentsMargins(12, 8, 12, 8)
        paused_layout.setSpacing(8)
        self._paused_text = make_label(
            "Paused · holds before the next observation or action. Stop still works.",
            12,
            500,
            "amber",
            wrap=True,
        )
        paused_layout.addWidget(self._paused_text, 1)
        layout.addWidget(self._paused_banner)

        # Approval card.
        self._approval_card = Card(accent="amber", radius=12)
        approval_layout = QVBoxLayout(self._approval_card)
        approval_layout.setContentsMargins(14, 11, 14, 11)
        approval_layout.setSpacing(6)
        approval_eyebrow = make_label("APPROVAL NEEDED", 10.5, 700, "amber")
        approval_layout.addWidget(approval_eyebrow)
        self._approval_title = make_label("", 15 if not compact else 13.5, 600, "ink", wrap=True)
        approval_layout.addWidget(self._approval_title)
        self._approval_details = QVBoxLayout()
        self._approval_details.setContentsMargins(0, 0, 0, 0)
        self._approval_details.setSpacing(3)
        approval_layout.addLayout(self._approval_details)
        self._approval_reason = make_label("", 12.5, 500, "amber", wrap=True)
        approval_layout.addWidget(self._approval_reason)
        approval_buttons = QHBoxLayout()
        approval_buttons.setContentsMargins(0, 4, 0, 0)
        approval_buttons.setSpacing(8)
        approval_buttons.addStretch(1)
        self._deny_button = PillButton("Don't allow", "ghost")
        self._allow_button = PillButton("Allow", "primary")
        self._deny_button.clicked.connect(lambda: self._resolve_approval(False))
        self._allow_button.clicked.connect(lambda: self._resolve_approval(True))
        approval_buttons.addWidget(self._deny_button)
        approval_buttons.addWidget(self._allow_button)
        approval_layout.addLayout(approval_buttons)
        self._approval_card.hide()
        layout.addWidget(self._approval_card)

        # Question card.
        self._question_card = Card(accent="amber", radius=12)
        question_layout = QVBoxLayout(self._question_card)
        question_layout.setContentsMargins(14, 11, 14, 11)
        question_layout.setSpacing(7)
        question_eyebrow = make_label("THE AGENT ASKS", 10.5, 700, "amber")
        question_layout.addWidget(question_eyebrow)
        self._question_label = make_label("", 14 if not compact else 13, 500, "ink", wrap=True)
        self._question_label.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        question_layout.addWidget(self._question_label)
        answer_row = QHBoxLayout()
        answer_row.setContentsMargins(0, 0, 0, 0)
        answer_row.setSpacing(8)
        self._answer_edit = QLineEdit()
        self._answer_edit.setPlaceholderText("Type your answer")
        self._answer_edit.setAccessibleName("Answer the agent's question")
        self._answer_edit.returnPressed.connect(self._submit_answer)
        self._answer_edit.textChanged.connect(lambda text: self._answer_button.setEnabled(bool(text.strip())))
        answer_row.addWidget(self._answer_edit, 1)
        self._answer_button = PillButton("Answer", "primary")
        self._answer_button.setEnabled(False)
        self._answer_button.clicked.connect(self._submit_answer)
        answer_row.addWidget(self._answer_button)
        question_layout.addLayout(answer_row)
        question_note = make_label("Typed answers only. A spoken “yes” never approves an action.", 11, 400, "quiet", wrap=True)
        question_layout.addWidget(question_note)
        self._question_card.hide()
        layout.addWidget(self._question_card)

        # Step log inside a calm Airflow card.
        self._log_card = Card(radius=12, alpha=0.55)
        log_card_layout = QVBoxLayout(self._log_card)
        log_card_layout.setContentsMargins(10, 7, 10, 7)
        log_card_layout.setSpacing(0)
        self._log_scroll = QScrollArea()
        self._log_scroll.setWidgetResizable(True)
        self._log_scroll.setFrameShape(QFrame.Shape.NoFrame)
        self._log_scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self._log_scroll.setMaximumHeight(64 if compact else 148)
        self._log_scroll.setMinimumHeight(0)
        self._log_container = QWidget()
        self._log_layout = QVBoxLayout(self._log_container)
        self._log_layout.setContentsMargins(0, 0, 0, 0)
        self._log_layout.setSpacing(5)
        self._log_scroll.setWidget(self._log_container)
        log_card_layout.addWidget(self._log_scroll)
        self._log_card.hide()
        layout.addWidget(self._log_card)

        # Final answer / stop reason.
        self._answer_label = make_label("", 15 if not compact else 14, 400, "ink", family="sans", wrap=True, selectable=True)
        self._answer_label.hide()
        layout.addWidget(self._answer_label)
        self._reason_card = Card(radius=12, alpha=0.55)
        reason_layout = QHBoxLayout(self._reason_card)
        reason_layout.setContentsMargins(12, 9, 12, 9)
        reason_layout.setSpacing(8)
        self._reason_label = make_label("", 12.5, 400, "quiet", wrap=True, selectable=True)
        self._reason_label.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Preferred)
        reason_layout.addWidget(self._reason_label, 1)
        self._reason_card.hide()
        layout.addWidget(self._reason_card)

        # Footer: privacy/context (left) + tokens & copy (right).
        footer = QHBoxLayout()
        footer.setContentsMargins(0, 0, 0, 0)
        footer.setSpacing(8)
        self._privacy_label = make_label("", 11, 400, "quiet", wrap=False)
        self._privacy_label.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Preferred)
        footer.addWidget(self._privacy_label, 1)
        footer.addStretch(1)
        self._tokens_label = make_label("", 11, 400, "quiet")
        footer.addWidget(self._tokens_label, 0, Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
        self._copy_button = PillButton("Copy", "quiet")
        self._copy_button.clicked.connect(self._copy_answer)
        self._copy_button.hide()
        footer.addWidget(self._copy_button, 0, Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
        layout.addLayout(footer)

        self.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Maximum)
        theme().changed.connect(self._restyle)
        self._restyle()

    def _restyle(self) -> None:
        self._goal.setFont(theme().font(16 if self._compact else 21, 500, "sans"))
        self._answer_label.setFont(theme().font(14 if self._compact else 15, 400, "sans"))
        self._approval_title.setFont(theme().font(13.5 if self._compact else 15, 600, "sans"))
        self._question_label.setFont(theme().font(13 if self._compact else 14, 500, "sans"))
        self.update()

    # Public API -------------------------------------------------------------
    def set_snapshot(self, snapshot: TaskSnapshot, privacy_label: str = "", observation_status: str = "") -> None:
        self._snapshot = snapshot
        self._privacy = privacy_label
        self._observation = observation_status
        self._goal.setText(snapshot.goal)
        phase = snapshot.phase
        paused = snapshot.paused
        active = snapshot.is_active
        log = snapshot.log
        self._steps_label.setText("")
        if log:
            count = len(log)
            self._steps_label.setText(f"{count} step" + ("" if count == 1 else "s"))
        self._badge.set_state(phase, paused)
        self._pause_button.setVisible(snapshot.can_pause)
        self._resume_button.setVisible(snapshot.can_resume)
        self._stop_button.setVisible(active)
        self._new_button.setVisible(not active and snapshot.state != "idle")
        self._paused_banner.setVisible(paused and active)
        self._progress.setVisible(active and phase.shows_progress_line and not paused)
        self._progress.set_active(active and phase.shows_progress_line and not paused)
        obs = observation_status if active and observation_status else ""
        self._observation_label.setText(obs)
        self._observation_label.setVisible(bool(obs))

        # Approval
        approval = snapshot.approval if active else None
        if approval is not None:
            if self._approval_id != approval.id or not self._approval_card.isVisible():
                self._approval_id = approval.id
                self._approval_resolved = False
                self._populate_approval(approval.details)
                self._allow_button.setEnabled(True)
                self._deny_button.setEnabled(True)
                QTimer.singleShot(0, self._focus_deny)
            self._approval_card.show()
        else:
            self._approval_id = None
            self._approval_card.hide()

        # Question
        question = snapshot.question if active else None
        if question is not None:
            if self._question_text != question:
                self._question_text = question
                self._question_label.setText(question)
                self._answer_edit.clear()
                self._answer_button.setEnabled(False)
                if self.isVisible():
                    QTimer.singleShot(0, self._focus_answer)
            self._question_card.show()
        else:
            self._question_text = None
            self._question_card.hide()
            self._answer_edit.clear()

        # Log
        signature = tuple((entry.id, entry.text, entry.outcome, entry.detail) for entry in log)
        if signature != self._log_signature:
            self._log_signature = signature
            self._rebuild_log(log)
        show_log = bool(log) and (snapshot.state != "finished" or (self._compact and active))
        self._log_card.setVisible(show_log)

        # Result
        if snapshot.state == "finished":
            self._answer_label.setText(snapshot.answer)
            self._answer_label.show()
            set_tone(self._answer_label, "ink")
            self._copy_button.setVisible(bool(snapshot.answer))
            self._reason_card.hide()
            self._reason_label.hide()
        elif snapshot.state == "stopped":
            self._answer_label.hide()
            self._copy_button.hide()
            is_failed = phase.kind == PhaseKind.FAILED
            self._reason_card.set_accent("danger" if is_failed else None)
            self._reason_label.setText(snapshot.reason or "Stopped.")
            set_tone(self._reason_label, "danger" if is_failed else "ink")
            self._reason_card.show()
            self._reason_label.show()
        else:
            self._answer_label.hide()
            self._reason_card.hide()
            self._reason_label.hide()
            self._copy_button.hide()

        self._privacy_label.setText(privacy_label)
        self._privacy_label.setVisible(bool(privacy_label))
        self._tokens_label.setText(f"{snapshot.tokens} tokens" if snapshot.tokens > 0 else "")
        self._tokens_label.setVisible(snapshot.tokens > 0)
        self._copy_button.setText("Copy")
        self._update_log_scroll_height()

    def _populate_approval(self, details: ApprovalDetails) -> None:
        self._approval_title.setText(details.raw_step or details.action)
        while self._approval_details.count():
            item = self._approval_details.takeAt(0)
            widget = item.widget()
            if widget is not None:
                widget.setParent(None)
                widget.deleteLater()
        for key, value in _approval_rows(details):
            row = QHBoxLayout()
            row.setContentsMargins(0, 0, 0, 0)
            row.setSpacing(6)
            key_label = make_label(key + ":", 12, 600, "quiet")
            key_label.setMinimumWidth(62)
            value_text = value if len(value) <= 300 else value[:299] + "…"
            value_label = make_label(value_text, 12.5, 400, "ink", family="mono" if key in ("Address", "Query", "Text") else "sans", wrap=True, selectable=True)
            value_label.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Preferred)
            row.addWidget(key_label, 0, Qt.AlignmentFlag.AlignTop)
            row.addWidget(value_label, 1)
            holder = QWidget()
            holder.setLayout(row)
            self._approval_details.addWidget(holder)
        self._approval_reason.setText(details.reason)

    def _resolve_approval(self, approved: bool) -> None:
        if self._approval_resolved:
            return
        self._approval_resolved = True
        self._allow_button.setEnabled(False)
        self._deny_button.setEnabled(False)
        self.approve.emit(bool(approved))

    def _focus_deny(self) -> None:
        if self._approval_card.isVisible():
            self._deny_button.setFocus()

    def _focus_answer(self) -> None:
        if self._question_card.isVisible():
            self._answer_edit.setFocus()

    def focus_answer(self) -> None:
        self._focus_answer()

    def focus_approval(self) -> None:
        self._focus_deny()

    def _submit_answer(self) -> None:
        text = self._answer_edit.text().strip()
        if not text:
            return
        self._answer_button.setEnabled(False)
        self.answer.emit(text)

    def _copy_answer(self) -> None:
        if self._snapshot is not None and self._snapshot.answer:
            clipboard = QApplication.clipboard()
            if clipboard is not None:
                clipboard.setText(self._snapshot.answer)
            self._copy_button.setText("Copied")

    def _rebuild_log(self, log: tuple[LogEntry, ...]) -> None:
        while self._log_layout.count():
            item = self._log_layout.takeAt(0)
            widget = item.widget()
            if widget is not None:
                widget.setParent(None)
                widget.deleteLater()
        entries = list(log)
        if self._compact:
            entries = entries[-2:]
        for entry in entries:
            row = QWidget()
            row_layout = QHBoxLayout(row)
            row_layout.setContentsMargins(0, 0, 0, 0)
            row_layout.setSpacing(7)
            mark = LogMark(entry.outcome)
            row_layout.addWidget(mark, 0, Qt.AlignmentFlag.AlignTop)
            text = entry.text
            tone_name = "ink" if entry.outcome in ("running", "done") else ("quiet" if entry.outcome == "declined" else "ink")
            label = make_label(text, 12.5, 400, tone_name, wrap=True, selectable=True)
            label.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Preferred)
            row_layout.addWidget(label, 1)
            self._log_layout.addWidget(row)
            if entry.detail and entry.outcome in ("failed", "declined"):
                detail = make_label(entry.detail, 11.5, 400, "danger" if entry.outcome == "failed" else "quiet", wrap=True, selectable=True)
                detail.setContentsMargins(23, 0, 0, 0)
                self._log_layout.addWidget(detail)
        QTimer.singleShot(0, self._scroll_log_bottom)

    def _scroll_log_bottom(self) -> None:
        bar = self._log_scroll.verticalScrollBar()
        if bar is not None:
            bar.setValue(bar.maximum())

    def _update_log_scroll_height(self) -> None:
        if not self._log_card.isVisible():
            return
        self._log_layout.activate()
        self._log_container.updateGeometry()
        content = max(self._log_container.sizeHint().height(), self._log_layout.sizeHint().height())
        limit = 80 if self._compact else 160
        # Give a small 4px cushion so 2 compact rows show cleanly without a scrollbar.
        self._log_scroll.setFixedHeight(max(24, min(limit, content + 4)))
