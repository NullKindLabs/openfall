"""Windwake Airflow Home window."""

from __future__ import annotations

from datetime import datetime
from typing import Optional

from PySide6.QtCore import QEvent, QSize, Qt, QTimer, Signal
from PySide6.QtGui import QFont, QKeySequence, QShortcut
from PySide6.QtWidgets import (
    QApplication,
    QFrame,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QMainWindow,
    QPushButton,
    QScrollArea,
    QSizePolicy,
    QStackedWidget,
    QVBoxLayout,
    QWidget,
)

from ..core.task_phase import PhaseKind, TaskPhase
from .controller import Activity, AppController
from .icons import glyph_icon, windwake_icon
from .task_views import AgentCardView, LogMark
from .theme import qcolor, rgba, theme
from .widgets import (
    AirflowBackdrop,
    AirflowProgressLine,
    AirflowRibbon,
    Card,
    Divider,
    IconButton,
    MicButton,
    PillButton,
    StateBadge,
    WindwakeIconWidget,
    make_label,
    set_tone,
)


class PromptEdit(QLineEdit):
    def __init__(self, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.setProperty("flat", True)
        self.setFont(theme().font(27, 500, "sans"))
        self.setPlaceholderText("")
        self.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.setClearButtonEnabled(False)
        self.setAccessibleName("Request")
        self.setAccessibleDescription("What should I do?")
        self.setFixedHeight(56)
        self._placeholder = QLabel("What should I do?", self)
        self._placeholder.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        self._placeholder.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.textChanged.connect(self._sync_placeholder)
        theme().changed.connect(self._restyle)
        self._restyle()

    def _restyle(self) -> None:
        self.setFont(theme().font(27, 500, "sans"))
        self._placeholder.setFont(theme().font(27, 500, "sans"))
        self._placeholder.setStyleSheet(f"color: {rgba(theme().palette.quiet, 0.82)}; background: transparent;")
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


class CurrentPageStack(QStackedWidget):
    def sizeHint(self) -> QSize:  # noqa: N802
        widget = self.currentWidget()
        return widget.sizeHint() if widget is not None else super().sizeHint()

    def minimumSizeHint(self) -> QSize:  # noqa: N802
        widget = self.currentWidget()
        return widget.minimumSizeHint() if widget is not None else super().minimumSizeHint()


class FooterBar(QWidget):
    def paintEvent(self, event) -> None:  # noqa: N802
        from PySide6.QtGui import QPainter

        p = theme().palette
        painter = QPainter(self)
        try:
            painter.fillRect(self.rect(), qcolor("#8CC8FF" if p.is_dark else "#142C4A", 0.035))
            line = "#A6D4FF" if p.is_dark else "#244669"
            painter.fillRect(0, 0, self.width(), 1, qcolor(line, 0.15))
        finally:
            painter.end()


class ExampleRow(QWidget):
    chosen = Signal(str)

    def __init__(self, text: str, badge: str, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        layout = QHBoxLayout(self)
        layout.setContentsMargins(10, 2, 10, 2)
        layout.setSpacing(8)
        self._button = QPushButton(text)
        self._button.setCursor(Qt.CursorShape.PointingHandCursor)
        self._button.setFont(theme().font(15.5, 400, "sans"))
        self._button.setFlat(True)
        self._button.setStyleSheet("QPushButton { text-align: left; background: transparent; border: none; padding: 6px 4px; }")
        self._button.clicked.connect(lambda: self.chosen.emit(text))
        layout.addWidget(self._button, 1)
        self._badge = make_label(badge, 11, 500, "quiet")
        self._badge.setStyleSheet(self._badge.styleSheet())
        layout.addWidget(self._badge, 0, Qt.AlignmentFlag.AlignVCenter)
        theme().changed.connect(self._restyle)
        self._restyle()

    def _restyle(self) -> None:
        self._button.setFont(theme().font(15.5, 400, "sans"))
        self._button.setStyleSheet(
            f"QPushButton {{ text-align: left; background: transparent; border: none; padding: 6px 4px; color: {theme().palette.falls}; }}"
            f"QPushButton:hover {{ color: {theme().palette.ink}; }}"
        )
        p = theme().palette
        self._badge.setStyleSheet(
            f"color: {p.quiet}; background-color: {rgba('#8CC8FF' if p.is_dark else '#142C4A', p.fill_alpha)}; "
            f"border-radius: 9px; padding: 2px 8px;"
        )


class HistoryRow(QFrame):
    runAgain = Signal(str)

    def __init__(self, item: Activity, can_run: bool, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.item = item
        self._expanded = False
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setStyleSheet("QFrame { background: transparent; border: none; }")
        layout = QHBoxLayout(self)
        layout.setContentsMargins(12, 9, 12, 9)
        layout.setSpacing(10)
        status = "Running" if item.outcome == "running" else ("Completed" if item.outcome == "done" else ("Failed" if self._looks_failed(item.result) else "Cancelled"))
        tone = "falls" if item.outcome == "running" else ("moss" if item.outcome == "done" else ("danger" if self._looks_failed(item.result) else "quiet"))
        mark = LogMark("running" if item.outcome == "running" else ("done" if item.outcome == "done" else ("failed" if self._looks_failed(item.result) else "declined")))
        layout.addWidget(mark, 0, Qt.AlignmentFlag.AlignTop)
        text_col = QVBoxLayout()
        text_col.setContentsMargins(0, 0, 0, 0)
        text_col.setSpacing(3)
        self._request = make_label(item.request, 15, 500, "ink", family="sans", wrap=True)
        text_col.addWidget(self._request)
        time_text = item.timestamp.strftime("%H:%M") if isinstance(item.timestamp, datetime) else ""
        status_row = QHBoxLayout()
        status_row.setContentsMargins(0, 0, 0, 0)
        status_row.setSpacing(7)
        self._status = make_label(status, 11, 600, tone)
        status_row.addWidget(self._status)
        status_row.addWidget(make_label(time_text, 11, 400, "quiet"))
        status_row.addStretch(1)
        text_col.addLayout(status_row)
        self._result_label: Optional[QLabel] = None
        if item.result:
            self._result_label = make_label(self._result_text(), 12.5, 400, "quiet", wrap=True, selectable=True)
            text_col.addWidget(self._result_label)
        layout.addLayout(text_col, 1)
        self._button = PillButton("Retry" if tone == "danger" else "Run again", "ghost")
        self._button.setEnabled(can_run and item.outcome != "running")
        self._button.clicked.connect(lambda: self.runAgain.emit(item.request))
        self._button.setVisible(item.outcome != "running")
        layout.addWidget(self._button, 0, Qt.AlignmentFlag.AlignTop)
        self.setToolTip("Click to expand or collapse the result")
        theme().changed.connect(self._restyle)

    @staticmethod
    def _looks_failed(reason: str) -> bool:
        lower = reason.strip().lower()
        if not lower:
            return False
        markers = ("stopped with esc", "stopped by voice", "stopped.", "stopped by user", "cancelled", "canceled", "replaced by a new task")
        return not any(lower.startswith(marker) for marker in markers)

    def _result_text(self) -> str:
        result = self.item.result
        if self._expanded or len(result) <= 170:
            return result
        return result[:169].rstrip() + "…"

    def _restyle(self) -> None:
        self._request.setFont(theme().font(15, 500, "sans"))
        self._status.setFont(theme().font(11, 600))

    def mouseReleaseEvent(self, event) -> None:  # noqa: N802
        if event.button() == Qt.MouseButton.LeftButton and not self._button.geometry().contains(event.position().toPoint()):
            self._expanded = not self._expanded
            if self._result_label is not None:
                self._result_label.setText(self._result_text())
        super().mouseReleaseEvent(event)


class HomeWindow(QMainWindow):
    openSettingsRequested = Signal(str)
    hideRequested = Signal()

    def __init__(self, controller: AppController, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.c = controller
        self._notice_text = ""
        self._notice_timer = QTimer(self)
        self._notice_timer.setSingleShot(True)
        self._notice_timer.timeout.connect(self._clear_notice)
        self._observation = ""
        self._question_focused_for: Optional[str] = None
        self._last_active = False

        self.setWindowTitle("Windwake")
        self.setWindowIcon(windwake_icon())
        self.resize(760, 840)
        self.setMinimumSize(500, 540)

        self._backdrop = AirflowBackdrop(self)
        self.setCentralWidget(self._backdrop)
        root = QVBoxLayout(self._backdrop)
        root.setContentsMargins(0, 0, 0, 0)
        root.setSpacing(0)

        root.addWidget(self._build_header())

        self._hero = QWidget()
        hero_layout = QVBoxLayout(self._hero)
        hero_layout.setContentsMargins(0, 0, 0, 0)
        hero_layout.setSpacing(0)
        self._stack = CurrentPageStack()
        self._stack.addWidget(self._build_idle_page())
        self._stack.addWidget(self._build_active_page())
        hero_layout.addWidget(self._stack)
        root.addWidget(self._hero)

        root.addWidget(Divider())

        self._drawer_scroll = QScrollArea()
        self._drawer_scroll.setWidgetResizable(True)
        self._drawer_scroll.setFrameShape(QFrame.Shape.NoFrame)
        self._drawer_scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        self._drawer_scroll.setWidget(self._build_drawer())
        self._drawer_scroll.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Expanding)
        root.addWidget(self._drawer_scroll, 1)

        root.addWidget(self._build_footer())

        # Keyboard shortcuts.
        esc = QShortcut(QKeySequence(Qt.Key.Key_Escape), self)
        esc.setContext(Qt.ShortcutContext.WidgetWithChildrenShortcut)
        esc.activated.connect(self._handle_escape)
        settings_shortcut = QShortcut(QKeySequence("Ctrl+,"), self)
        settings_shortcut.setContext(Qt.ShortcutContext.WindowShortcut)
        settings_shortcut.activated.connect(lambda: self.openSettingsRequested.emit(""))
        refresh_shortcut = QShortcut(QKeySequence("Ctrl+R"), self)
        refresh_shortcut.setContext(Qt.ShortcutContext.WindowShortcut)
        refresh_shortcut.activated.connect(lambda: self.c.refresh_capabilities_async())

        # Controller wiring.
        self.c.snapshotChanged.connect(self._on_snapshot)
        self.c.activityChanged.connect(self._rebuild_drawer)
        self.c.prefsChanged.connect(self._on_prefs_changed)
        self.c.providerChanged.connect(self._on_provider_changed)
        self.c.catalogChanged.connect(self._on_provider_changed)
        self.c.capabilitiesChanged.connect(self._on_capabilities_changed)
        self.c.speechChanged.connect(self._on_speech_changed)
        self.c.speechPreview.connect(self._on_speech_preview)
        self.c.speechNotice.connect(self._show_notice)
        self.c.notice.connect(self._show_notice)
        self.c.observationStatusChanged.connect(self._on_observation_status)
        self.c.historyChanged.connect(self._on_capabilities_changed)
        self.c.themeChanged.connect(self._on_theme_changed)
        self.c.hotkeyStatusChanged.connect(self._refresh_footer)

        theme().changed.connect(self._on_theme_changed)
        self._apply_theme()
        self._on_snapshot(self.c.snapshot())
        self._rebuild_drawer()
        self._refresh_footer()
        QTimer.singleShot(0, self._initial_focus)

    # --- Header --------------------------------------------------------------
    def _build_header(self) -> QWidget:
        header = QWidget()
        layout = QHBoxLayout(header)
        layout.setContentsMargins(22, 14, 22, 8)
        layout.setSpacing(9)
        icon = WindwakeIconWidget(26)
        layout.addWidget(icon)
        title = make_label("Windwake", 14.5, 600, "ink")
        layout.addWidget(title)
        layout.addStretch(1)
        self._header_badge = StateBadge(shows_source=True)
        layout.addWidget(self._header_badge)
        self._appearance_button = IconButton("moon", "Appearance: Dark (click to switch)", 30)
        self._appearance_button.clicked.connect(self.c.cycle_appearance)
        layout.addWidget(self._appearance_button)
        self._drawer_button = IconButton("panel", "Hide setup and history", 30)
        self._drawer_button.clicked.connect(self._toggle_drawer)
        layout.addWidget(self._drawer_button)
        self._settings_button = IconButton("gear", "Settings (Ctrl+,)", 30)
        self._settings_button.clicked.connect(lambda: self.openSettingsRequested.emit(""))
        layout.addWidget(self._settings_button)
        return header

    def _toggle_drawer(self) -> None:
        visible = not self._drawer_scroll.isVisible()
        self._drawer_scroll.setVisible(visible)
        self._drawer_button.setToolTip("Hide setup and history" if visible else "Show setup and history")
        self._drawer_button.setAccessibleName(self._drawer_button.toolTip())

    # --- Idle hero -----------------------------------------------------------
    def _build_idle_page(self) -> QWidget:
        page = QWidget()
        layout = QVBoxLayout(page)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(0)
        self._ribbon = AirflowRibbon(96)
        layout.addWidget(self._ribbon)
        self._idle_progress_wrap = QWidget()
        self._idle_progress_wrap.setFixedHeight(96)
        prog_layout = QHBoxLayout(self._idle_progress_wrap)
        prog_layout.setContentsMargins(56, 0, 56, 0)
        self._idle_progress = AirflowProgressLine(3)
        prog_layout.addWidget(self._idle_progress)
        self._idle_progress_wrap.hide()
        layout.addWidget(self._idle_progress_wrap)
        self._prompt = PromptEdit()
        self._prompt.textEdited.connect(self._on_prompt_edited)
        self._prompt.returnPressed.connect(self._submit_prompt)
        prompt_row = QHBoxLayout()
        prompt_row.setContentsMargins(30, 0, 30, 0)
        prompt_row.addWidget(self._prompt, 1)
        layout.addLayout(prompt_row)
        self._hint = make_label("", 12.5, 400, "quiet", wrap=True)
        self._hint.setAlignment(Qt.AlignmentFlag.AlignHCenter)
        hint_row = QHBoxLayout()
        hint_row.setContentsMargins(30, 4, 30, 6)
        hint_row.addWidget(self._hint, 1)
        layout.addLayout(hint_row)
        action_row = QHBoxLayout()
        action_row.setContentsMargins(24, 4, 24, 22)
        action_row.setSpacing(10)
        action_row.addStretch(1)
        self._cancel_button = PillButton("Cancel", "ghost")
        self._cancel_button.clicked.connect(self._cancel_draft)
        action_row.addWidget(self._cancel_button)
        self._run_button = PillButton("Run task  ↵", "primary")
        self._run_button.clicked.connect(self._submit_prompt)
        action_row.addWidget(self._run_button)
        self._mic_button = MicButton(38)
        self._mic_button.clicked.connect(self._toggle_mic)
        action_row.addWidget(self._mic_button)
        action_row.addStretch(1)
        layout.addLayout(action_row)
        return page

    def _build_active_page(self) -> QWidget:
        page = QWidget()
        layout = QVBoxLayout(page)
        layout.setContentsMargins(22, 8, 22, 18)
        layout.setSpacing(0)
        self._active_page_layout = layout
        self._card = AgentCardView(compact=False)
        self._card.approve.connect(self.c.respond_approval)
        self._card.answer.connect(self.c.answer_question)
        self._card.stop.connect(lambda: self.c.stop_task("Stopped."))
        self._card.pause.connect(self.c.pause_task)
        self._card.resume.connect(self.c.resume_task)
        self._card.newRequest.connect(self.c.clear_task)
        layout.addWidget(self._card)
        return page

    def _update_active_margins(self) -> None:
        side = max(22, (self.width() - 720) // 2 + 6)
        self._active_page_layout.setContentsMargins(side, 8, side, 18)

    def resizeEvent(self, event) -> None:  # noqa: N802
        super().resizeEvent(event)
        if hasattr(self, "_active_page_layout"):
            self._update_active_margins()
        if hasattr(self, "_data_button"):
            self._refresh_footer()

    # --- Drawer --------------------------------------------------------------
    def _build_drawer(self) -> QWidget:
        container = QWidget()
        outer = QHBoxLayout(container)
        outer.setContentsMargins(0, 0, 0, 0)
        outer.setSpacing(0)
        outer.setAlignment(Qt.AlignmentFlag.AlignHCenter)
        self._drawer_inner = QWidget()
        self._drawer_inner.setMaximumWidth(780)
        self._drawer_inner.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Preferred)
        self._drawer_layout = QVBoxLayout(self._drawer_inner)
        self._drawer_layout.setContentsMargins(24, 14, 24, 18)
        self._drawer_layout.setSpacing(16)
        outer.addWidget(self._drawer_inner, 1)
        return container

    def _clear_layout(self, layout) -> None:
        while layout.count():
            item = layout.takeAt(0)
            widget = item.widget()
            if widget is not None:
                widget.setParent(None)
                widget.deleteLater()
            else:
                child = item.layout()
                if child is not None:
                    self._clear_layout(child)

    def _section_title(self, title: str, trailing: Optional[QWidget] = None) -> QWidget:
        row = QWidget()
        layout = QHBoxLayout(row)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(6)
        layout.addWidget(make_label(title, 12, 600, "quiet"))
        layout.addStretch(1)
        if trailing is not None:
            layout.addWidget(trailing)
        return row

    def _rebuild_drawer(self) -> None:
        self._clear_layout(self._drawer_layout)
        if not self.c.remote_notice_acknowledged():
            self._drawer_layout.addWidget(self._build_notice_banner())
        setup = self.c.setup_items()
        if setup:
            self._drawer_layout.addWidget(self._build_setup_section(setup))
        activity = self.c.activity()
        if activity:
            self._drawer_layout.addWidget(self._build_history_section(activity))
        else:
            self._drawer_layout.addWidget(self._build_examples())
        self._drawer_layout.addStretch(1)

    def _build_notice_banner(self) -> QWidget:
        card = Card(accent="falls", radius=14)
        layout = QHBoxLayout(card)
        layout.setContentsMargins(14, 12, 12, 12)
        layout.setSpacing(12)
        col = QVBoxLayout()
        col.setContentsMargins(0, 0, 0, 0)
        col.setSpacing(3)
        col.addWidget(make_label("What remote tasks can send", 12.5, 600, "ink"))
        body = (
            "For multi-step tasks, your request, step history and the readable text and control names of apps granted "
            "to the task go to your chosen AI provider. A local model keeps them on this computer. Spoken audio is "
            "transcribed locally and never uploaded; no screen capture or background collection runs on desktop. "
            "Keys stay in your system keyring or memory only."
        )
        col.addWidget(make_label(body, 11.5, 400, "quiet", wrap=True))
        layout.addLayout(col, 1)
        button = PillButton("Got it", "ghost")
        button.clicked.connect(self.c.acknowledge_remote_notice)
        layout.addWidget(button, 0, Qt.AlignmentFlag.AlignTop)
        return card

    def _build_setup_section(self, items: list[dict[str, str]]) -> QWidget:
        container = QWidget()
        layout = QVBoxLayout(container)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(6)
        layout.addWidget(self._section_title("Still to set up"))
        card = Card(radius=14)
        card_layout = QVBoxLayout(card)
        card_layout.setContentsMargins(0, 0, 0, 0)
        card_layout.setSpacing(0)
        for index, item in enumerate(items):
            if index > 0:
                divider = Divider()
                divider.setContentsMargins(14, 0, 14, 0)
                holder = QWidget()
                hl = QVBoxLayout(holder)
                hl.setContentsMargins(14, 0, 14, 0)
                hl.addWidget(divider)
                card_layout.addWidget(holder)
            row = QWidget()
            row_layout = QHBoxLayout(row)
            row_layout.setContentsMargins(14, 10, 14, 10)
            row_layout.setSpacing(12)
            col = QVBoxLayout()
            col.setContentsMargins(0, 0, 0, 0)
            col.setSpacing(2)
            col.addWidget(make_label(item["title"], 13, 500, "ink"))
            col.addWidget(make_label(item["detail"], 12, 400, "quiet", wrap=True))
            row_layout.addLayout(col, 1)
            button = PillButton(item["button"], "primary" if index == 0 else "ghost")
            button.clicked.connect(lambda _checked=False, target=item["id"]: self._open_setup(target))
            row_layout.addWidget(button, 0, Qt.AlignmentFlag.AlignVCenter)
            card_layout.addWidget(row)
        layout.addWidget(card)
        return container

    def _open_setup(self, target: str) -> None:
        page = {"ai": "ai", "permissions": "permissions", "voice": "voice"}.get(target, "")
        self.openSettingsRequested.emit(page)

    def _examples(self) -> list[tuple[str, str]]:
        apps = self.c.installed_apps()
        preferred = ["Firefox", "Google Chrome", "Files", "File Explorer", "Calculator", "Notepad", "TextEdit", "Visual Studio Code"]
        app = next((name for name in preferred if name in apps), apps[0] if apps else "Calculator")
        return [
            (f"Open {app}", "Local command"),
            ("What is 15% of 8,500?", "Instant"),
            ("Search for the weather in Paris", "Browser"),
            ("Open my CI dashboard and tell me what failed", "Multi-step"),
        ]

    def _build_examples(self) -> QWidget:
        container = QWidget()
        layout = QVBoxLayout(container)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(6)
        layout.addWidget(self._section_title("Try one of these"))
        card = Card(radius=14)
        card_layout = QVBoxLayout(card)
        card_layout.setContentsMargins(4, 4, 4, 4)
        card_layout.setSpacing(0)
        examples = self._examples()
        for index, (text, badge) in enumerate(examples):
            if index > 0:
                holder = QWidget()
                hl = QVBoxLayout(holder)
                hl.setContentsMargins(14, 0, 14, 0)
                hl.addWidget(Divider())
                card_layout.addWidget(holder)
            row = ExampleRow(text, badge)
            row.chosen.connect(self._fill_prompt)
            card_layout.addWidget(row)
        layout.addWidget(card)
        return container

    def _build_history_section(self, activity: list[Activity]) -> QWidget:
        container = QWidget()
        layout = QVBoxLayout(container)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(6)
        header = QWidget()
        header_layout = QHBoxLayout(header)
        header_layout.setContentsMargins(0, 0, 0, 0)
        header_layout.setSpacing(6)
        header_layout.addWidget(make_label("This session", 12, 600, "quiet"))
        header_layout.addWidget(make_label("· cleared on quit", 11.5, 400, "quiet"))
        header_layout.addStretch(1)
        clear = PillButton("Clear", "quiet")
        clear.clicked.connect(self.c.clear_activity)
        header_layout.addWidget(clear)
        layout.addWidget(header)
        card = Card(radius=14)
        card_layout = QVBoxLayout(card)
        card_layout.setContentsMargins(0, 0, 0, 0)
        card_layout.setSpacing(0)
        active = self.c.snapshot().is_active
        visible = [item for item in reversed(activity) if not (item.outcome == "running" and active)]
        if not visible:
            placeholder = make_label("The current task is shown above.", 12, 400, "quiet")
            holder = QWidget()
            hl = QVBoxLayout(holder)
            hl.setContentsMargins(14, 12, 14, 12)
            hl.addWidget(placeholder)
            card_layout.addWidget(holder)
        else:
            for index, item in enumerate(visible[:30]):
                if index > 0:
                    holder = QWidget()
                    hl = QVBoxLayout(holder)
                    hl.setContentsMargins(14, 0, 14, 0)
                    hl.addWidget(Divider())
                    card_layout.addWidget(holder)
                row = HistoryRow(item, can_run=not active)
                row.runAgain.connect(self._run_again)
                card_layout.addWidget(row)
        layout.addWidget(card)
        return container

    # --- Footer --------------------------------------------------------------
    def _build_footer(self) -> QWidget:
        footer = FooterBar()
        layout = QHBoxLayout(footer)
        layout.setContentsMargins(22, 9, 22, 9)
        layout.setSpacing(8)
        self._provider_button = PillButton("AI · Not set up", "quiet")
        self._provider_button.clicked.connect(lambda: self.openSettingsRequested.emit("ai"))
        layout.addWidget(self._provider_button)
        layout.addWidget(make_label("·", 11.5, 400, "quiet"))
        self._speech_button = PillButton("Speech · Not set up", "quiet")
        self._speech_button.clicked.connect(lambda: self.openSettingsRequested.emit("voice"))
        layout.addWidget(self._speech_button)
        self._dot2 = make_label("·", 11.5, 400, "quiet")
        layout.addWidget(self._dot2)
        self._data_button = PillButton("Data notice", "quiet")
        self._data_button.clicked.connect(self._show_data_notice)
        layout.addWidget(self._data_button)
        layout.addStretch(1)
        self._hotkey_label = make_label("Ctrl+Alt+Space", 11, 500, "quiet", family="mono")
        layout.addWidget(self._hotkey_label)
        self._esc_label = make_label("Esc to stop", 11.5, 500, "quiet")
        layout.addWidget(self._esc_label)
        theme().changed.connect(self._style_footer)
        return footer

    def _style_footer(self) -> None:
        p = theme().palette
        bg = rgba("#8CC8FF" if p.is_dark else "#142C4A", p.fill_alpha)
        self._hotkey_label.setStyleSheet(
            f"color: {p.quiet}; background-color: {bg}; border-radius: 6px; padding: 3px 7px; border: 1px solid {rgba('#A6D4FF' if p.is_dark else '#244669', 0.12)};"
        )

    def _show_data_notice(self) -> None:
        self.c.reset_remote_notice()
        self._drawer_scroll.setVisible(True)
        self._drawer_button.setToolTip("Hide setup and history")
        self._drawer_button.setAccessibleName("Hide setup and history")
        self._rebuild_drawer()
        self._drawer_scroll.verticalScrollBar().setValue(0)

    # --- Actions -------------------------------------------------------------
    def _initial_focus(self) -> None:
        if self._stack.currentIndex() == 0:
            self._prompt.setFocus()

    def _fill_prompt(self, text: str) -> None:
        self.c.cancel_pending_speech()
        self._prompt.setText(text)
        self._prompt.setFocus()
        self._refresh_idle_state()

    def _on_prompt_edited(self, _text: str) -> None:
        self.c.cancel_pending_speech()
        self._clear_notice()
        self._refresh_idle_state()

    def _submit_prompt(self) -> None:
        text = self._prompt.text().strip()
        if not text:
            return
        self.c.cancel_pending_speech()
        if self._stack.currentIndex() != 0 and self.c.snapshot().is_active:
            return
        if self.c.submit_request(text):
            self._prompt.clear()
        self._refresh_idle_state()

    def _cancel_draft(self) -> None:
        if self.c._listening or self.c._transcribing:
            self.c.cancel_listening()
        self.c.cancel_pending_speech()
        self._prompt.clear()
        self._clear_notice()
        self._refresh_idle_state()

    def _toggle_mic(self) -> None:
        if self.c._listening:
            self.c.stop_listening()
        else:
            self.c.start_listening()
        self._refresh_idle_state()

    def _handle_escape(self) -> None:
        snap = self.c.snapshot()
        if snap.is_active:
            self.c.stop_task("Stopped with Esc.")
            return
        if self.c._listening or self.c._transcribing:
            self.c.cancel_listening()
            self._refresh_idle_state()
            return
        if self._prompt.text():
            self.c.cancel_pending_speech()
            self._prompt.clear()
            self._clear_notice()
            self._refresh_idle_state()
            return
        if snap.state != "idle":
            self.c.clear_task()
            return
        return

    def _run_again(self, request: str) -> None:
        self.c.cancel_pending_speech()
        self.c.run_again(request)

    def _show_notice(self, text: str) -> None:
        self._notice_text = text
        self._notice_timer.start(5000)
        self._refresh_idle_state()

    def _clear_notice(self) -> None:
        if self._notice_text:
            self._notice_text = ""
            self._notice_timer.stop()
            self._refresh_idle_state()

    # --- State updates -------------------------------------------------------
    def _on_snapshot(self, snap) -> None:
        active = snap.is_active
        if snap.state == "idle":
            self._stack.setCurrentIndex(0)
            self._stack.updateGeometry()
            self._question_focused_for = None
            self._refresh_idle_state()
            QTimer.singleShot(0, self._initial_focus)
        else:
            self._stack.setCurrentIndex(1)
            self._stack.updateGeometry()
            self._update_active_margins()
            self._card.set_snapshot(snap, self.c.privacy_label(), self._observation if snap.is_active else "")
            if snap.question and self._question_focused_for != snap.question:
                self._question_focused_for = snap.question
                QTimer.singleShot(50, self._card.focus_answer)
            if not snap.question:
                self._question_focused_for = None
        if active != self._last_active:
            self._last_active = active
            self._rebuild_drawer()
        self._refresh_footer()
        self._refresh_header_badge()

    def _on_observation_status(self, text: str) -> None:
        self._observation = text
        snap = self.c.snapshot()
        if self._stack.currentIndex() == 1 and snap.state != "idle":
            self._card.set_snapshot(snap, self.c.privacy_label(), text if snap.is_active else "")

    def _on_provider_changed(self, _provider_id: str) -> None:
        self._refresh_footer()
        self._rebuild_drawer()

    def _on_capabilities_changed(self) -> None:
        self._rebuild_drawer()
        self._refresh_footer()

    def _on_prefs_changed(self) -> None:
        self._refresh_footer()
        self._update_appearance_button()
        self._rebuild_drawer()

    def _on_theme_changed(self) -> None:
        self._apply_theme()
        self._refresh_footer()
        self._update_appearance_button()
        self._refresh_header_badge()
        self._refresh_idle_state()
        self._backdrop.update()

    def _apply_theme(self) -> None:
        self._prompt.setFont(theme().font(27, 500, "sans"))
        self._hint.setFont(theme().font(12.5, 400, "sans"))
        self._style_footer()
        self._update_appearance_button()

    def _update_appearance_button(self) -> None:
        p = theme().palette
        mode = self.c.appearance()
        glyph = "moon" if mode == "dark" else ("sun" if mode == "light" else "half")
        label = {"dark": "Dark", "light": "Light", "system": "System"}.get(mode, "Dark")
        self._appearance_button.set_glyph(glyph, f"Appearance: {label} (click to switch)")

    def _on_speech_changed(self) -> None:
        self._refresh_idle_state()
        self._refresh_footer()
        self._refresh_header_badge()
        self._rebuild_drawer()

    def _on_speech_preview(self, text: str) -> None:
        if text:
            self._prompt.setText(text)
            if self._stack.currentIndex() == 0:
                self._prompt.setFocus()
        else:
            # Clear only when the prompt still holds the voice preview or was committed.
            if not self.c.has_pending_speech_preview() and self._stack.currentIndex() == 0:
                self._prompt.clear()
        self._refresh_idle_state()

    def _refresh_footer(self) -> None:
        narrow = self.width() < 600
        provider_summary = self.c.provider_summary()
        speech_label = self.c.speech_label()
        provider_full = "AI · " + provider_summary
        speech_full = "Speech · " + speech_label
        provider_text = provider_full
        speech_text = speech_full
        if narrow:
            if len(provider_text) > 24:
                provider_text = provider_text[:23].rstrip() + "…"
            if len(speech_text) > 22:
                speech_text = speech_text[:21].rstrip() + "…"
        self._provider_button.setText(provider_text)
        self._provider_button.setAccessibleName(provider_full)
        self._provider_button.setAccessibleDescription("Open AI provider and model settings")
        self._speech_button.setText(speech_text)
        self._speech_button.setAccessibleName(speech_full)
        self._speech_button.setAccessibleDescription("Open local speech settings")
        self._speech_button.setToolTip("Open local speech settings · " + speech_label)
        self._provider_button.setToolTip("Open AI provider and model settings · " + provider_summary)
        show_hotkey = self.c.hotkey_enabled() and not narrow
        self._hotkey_label.setVisible(show_hotkey)
        self._hotkey_label.setToolTip(self.c.hotkey_status_text())
        snap = self.c.snapshot()
        active = snap.is_active or bool(self._prompt.text().strip())
        self._esc_label.setVisible(active)
        self._dot2.setVisible(not narrow)
        self._data_button.setVisible(not narrow)

    def _display_phase(self) -> tuple[TaskPhase, bool]:
        snap = self.c.snapshot()
        if snap.state != "idle":
            return snap.phase, snap.paused
        status = self.c.speech_status()
        if status.get("transcribing"):
            return TaskPhase.transcribing(), False
        if status.get("listening"):
            return TaskPhase.listening(), False
        if self._prompt.text().strip():
            return TaskPhase.typing(), False
        return TaskPhase.idle(), False

    def _refresh_header_badge(self) -> None:
        phase, paused = self._display_phase()
        self._header_badge.set_state(phase, paused)

    def _refresh_idle_state(self) -> None:
        if self._stack.currentIndex() != 0:
            self._refresh_header_badge()
            return
        text = self._prompt.text()
        busy_voice = self.c.speech_status()
        listening = bool(busy_voice.get("listening"))
        transcribing = bool(busy_voice.get("transcribing"))
        has_draft = bool(text.strip())
        show_progress = transcribing or self.c.has_pending_speech_preview()
        self._ribbon.setVisible(not show_progress)
        self._ribbon.set_live(listening and not show_progress)
        self._idle_progress_wrap.setVisible(show_progress)
        self._idle_progress.set_active(show_progress)
        self._mic_button.set_live(listening)
        self._cancel_button.setVisible(listening or transcribing or has_draft or self.c.has_pending_speech_preview())
        self._cancel_button.setText("Stop" if (listening or transcribing) else "Cancel")
        self._run_button.setVisible(has_draft and not transcribing)
        self._mic_button.setVisible(not has_draft)
        self._mic_button.setEnabled(not transcribing)

        if self._notice_text:
            self._hint.setText(self._notice_text)
            set_tone(self._hint, "amber")
        else:
            status = self.c.speech_status()
            if listening:
                hint = "Listening on this computer · click the microphone or press Esc to stop"
            elif transcribing:
                hint = "Transcribing locally on this computer…"
            elif self.c.has_pending_speech_preview():
                hint = "Starting in a moment · keep talking, type to edit, or press Esc to cancel"
            elif has_draft:
                hint = "Press Return to run it. Local commands like “Open Notes” work without an AI provider."
            elif not status["ready"]:
                hint = "Local commands like “Open Calculator” work without an AI provider. Local speech is not set up; typing always works."
            else:
                hint = "Press Return to run. Ctrl+Alt+Space opens the compact bar over other apps."
            self._hint.setText(hint)
            set_tone(self._hint, "quiet")
        self._refresh_header_badge()
        self._refresh_footer_esc()

    def _refresh_footer_esc(self) -> None:
        snap = self.c.snapshot()
        active = snap.is_active or bool(self._prompt.text().strip()) or self.c._listening or self.c._transcribing
        self._esc_label.setVisible(active)
