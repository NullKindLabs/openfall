"""Windwake Airflow (A) visual system for the desktop app.

Ports the palette, typography roles and surface tokens from the macOS
`Look.swift` / `WindwakeMark.swift` / `AirflowRibbon.swift` design. Dark is the
default; Light and System are supported with equal contrast.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Optional

from PySide6.QtCore import QObject, Qt, Signal
from PySide6.QtGui import QColor, QFont, QFontDatabase, QGuiApplication
from PySide6.QtWidgets import QApplication, QWidget

RIBBON_DARK = ("#7AE2FF", "#3B8BFF", "#6B7BFF", "#4ADBF0")
RIBBON_LIGHT = ("#63CBFF", "#2165EF", "#3749E1", "#31C7E9")


@dataclass(frozen=True)
class Palette:
    is_dark: bool
    ground_top: str
    ground_mid: str
    ground_bottom: str
    ground: str
    surface: str
    surface_strong: str
    ink: str
    quiet: str
    falls: str
    amber: str
    moss: str
    danger: str
    on_falls: str
    on_danger: str
    line_alpha: float
    fill_alpha: float
    stroke_alpha: float
    ribbon: tuple[str, ...]


DARK = Palette(
    is_dark=True,
    ground_top="#071222",
    ground_mid="#0E223F",
    ground_bottom="#09182D",
    ground="#0A1A30",
    surface="#0F223A",
    surface_strong="#132944",
    ink="#EEF6FF",
    quiet="#9CBCE0",
    falls="#67B9FF",
    amber="#F5BE62",
    moss="#6FD5A4",
    danger="#FF8C87",
    on_falls="#071529",
    on_danger="#240706",
    line_alpha=0.15,
    fill_alpha=0.08,
    stroke_alpha=0.16,
    ribbon=RIBBON_DARK,
)

LIGHT = Palette(
    is_dark=False,
    ground_top="#FCFEFF",
    ground_mid="#E5F3FF",
    ground_bottom="#FAFDFF",
    ground="#F1F8FF",
    surface="#FFFFFF",
    surface_strong="#F8FCFF",
    ink="#142C4A",
    quiet="#45607D",
    falls="#1E56C1",
    amber="#8A4A00",
    moss="#1D6542",
    danger="#A8221B",
    on_falls="#FFFFFF",
    on_danger="#FFFFFF",
    line_alpha=0.15,
    fill_alpha=0.08,
    stroke_alpha=0.16,
    ribbon=RIBBON_LIGHT,
)


def qcolor(hex_color: str, alpha: float = 1.0) -> QColor:
    color = QColor(hex_color)
    if alpha < 1.0:
        color.setAlphaF(max(0.0, min(1.0, alpha)))
    return color


def rgba(hex_color: str, alpha: float) -> str:
    color = QColor(hex_color)
    return f"rgba({color.red()}, {color.green()}, {color.blue()}, {max(0, min(100, round(alpha * 100)))}%)"


class Theme(QObject):
    changed = Signal()

    def __init__(self) -> None:
        super().__init__()
        self._mode = "dark"
        self._reduce_motion = False
        self._serif: Optional[str] = None
        self._sans: Optional[str] = None
        self._mono: Optional[str] = None
        app = QGuiApplication.instance()
        if app is not None:
            self._connect_hints(app)

    def _connect_hints(self, app) -> None:
        try:
            hints = app.styleHints()
            signal = getattr(hints, "colorSchemeChanged", None)
            if signal is not None:
                signal.connect(self._system_scheme_changed)
        except Exception:
            pass

    def _system_scheme_changed(self, *_args) -> None:
        if self._mode == "system":
            self.changed.emit()

    # State ------------------------------------------------------------------
    @property
    def mode(self) -> str:
        return self._mode

    @property
    def reduce_motion(self) -> bool:
        return self._reduce_motion

    def set(self, mode: str, reduce_motion: Optional[bool] = None) -> None:
        if mode not in ("dark", "light", "system"):
            mode = "dark"
        changed = mode != self._mode
        self._mode = mode
        if reduce_motion is not None and reduce_motion != self._reduce_motion:
            self._reduce_motion = bool(reduce_motion)
            changed = True
        if changed:
            app = QApplication.instance()
            if app is not None:
                try:
                    apply_app_theme(app)
                except Exception:
                    pass
            self.changed.emit()

    def cycle_mode(self) -> str:
        order = ("dark", "light", "system")
        self.set(order[(order.index(self._mode) + 1) % len(order)])
        return self._mode

    def _system_dark(self) -> bool:
        app = QGuiApplication.instance()
        if app is None:
            return True
        try:
            hints = app.styleHints()
            scheme = hints.colorScheme()
            if scheme == Qt.ColorScheme.Dark:
                return True
            if scheme == Qt.ColorScheme.Light:
                return False
        except Exception:
            pass
        try:
            return app.palette().window().color().lightness() < 128
        except Exception:
            return True

    @property
    def is_dark(self) -> bool:
        if self._mode == "dark":
            return True
        if self._mode == "light":
            return False
        return self._system_dark()

    @property
    def palette(self) -> Palette:
        return DARK if self.is_dark else LIGHT

    # Typography -------------------------------------------------------------
    def _families(self) -> None:
        if self._serif is not None:
            return
        try:
            families = set(QFontDatabase.families())
        except Exception:
            families = set()

        def pick(candidates: tuple[str, ...], fallback: str) -> str:
            for family in candidates:
                if family in families:
                    return family
            return fallback

        self._serif = pick(("Georgia", "Noto Serif", "DejaVu Serif", "Liberation Serif", "Times New Roman"), "serif")
        self._sans = pick(
            ("Inter", "Segoe UI Variable", "Segoe UI", "Ubuntu Sans", "Cantarell", "Noto Sans", "DejaVu Sans"),
            "sans-serif",
        )
        self._mono = pick(
            ("JetBrains Mono", "Cascadia Mono", "Consolas", "Ubuntu Mono", "DejaVu Sans Mono", "Noto Sans Mono"),
            "monospace",
        )

    def font(self, size: float, weight: int = 400, family: str = "sans") -> QFont:
        self._families()
        name = self._serif if family == "serif" else self._mono if family == "mono" else self._sans
        font = QFont(name)
        font.setPixelSize(max(7, int(round(size))))
        font.setWeight(QFont.Weight(weight))
        if family == "sans":
            try:
                font.setHintingPreference(QFont.HintingPreference.PreferDefaultHinting)
            except Exception:
                pass
        return font

    def style(self, *names: str) -> str:
        return " ".join(names)

    def tint(self, token: str) -> str:
        p = self.palette
        return {
            "fall": p.falls,
            "falls": p.falls,
            "picked": p.falls,
            "recording": p.falls,
            "warning": p.amber,
            "danger": p.danger,
            "error": p.danger,
            "muted": p.quiet,
            "ready": p.ink,
            "success": p.moss,
            "moss": p.moss,
            "amber": p.amber,
            "quiet": p.quiet,
            "ink": p.ink,
            "falls": p.falls,
        }.get(token, p.falls)


# Application-wide singleton created lazily after QApplication exists.
_theme: Optional[Theme] = None


def theme() -> Theme:
    global _theme
    if _theme is None:
        _theme = Theme()
    return _theme


def reset_theme_for_tests() -> Theme:
    global _theme
    _theme = Theme()
    return _theme


def qss() -> str:
    t = theme()
    p = t.palette
    line = rgba(p.ink if not p.is_dark else "#A6D4FF", p.line_alpha)
    stroke = rgba(p.ink if not p.is_dark else "#A6D4FF", p.stroke_alpha)
    fill = rgba("#8CC8FF" if p.is_dark else "#142C4A", p.fill_alpha)
    fill_strong = rgba("#8CC8FF" if p.is_dark else "#142C4A", p.fill_alpha * 1.7)
    fill_hover = rgba("#8CC8FF" if p.is_dark else "#142C4A", p.fill_alpha * 2.1)
    p_falls = p.falls
    return f"""
    QWidget {{
        color: {p.ink};
        selection-background-color: {p.falls};
        selection-color: {p.on_falls};
    }}
    QToolTip {{
        background-color: {p.surface_strong};
        color: {p.ink};
        border: 1px solid {stroke};
        padding: 5px 8px;
        border-radius: 6px;
    }}
    QLabel {{ background: transparent; }}
    QLabel[tone="ink"] {{ color: {p.ink}; }}
    QLabel[tone="quiet"] {{ color: {p.quiet}; }}
    QLabel[tone="falls"] {{ color: {p.falls}; }}
    QLabel[tone="amber"] {{ color: {p.amber}; }}
    QLabel[tone="moss"] {{ color: {p.moss}; }}
    QLabel[tone="danger"] {{ color: {p.danger}; }}
    QLabel[tone="on_falls"] {{ color: {p.on_falls}; }}
    QLabel[tone="eyebrow"] {{ color: {p.quiet}; font-weight: 600; }}

    QLineEdit, QComboBox {{
        background-color: {fill};
        border: 1px solid {line};
        border-radius: 10px;
        padding: 7px 10px;
        color: {p.ink};
    }}
    QComboBox {{ padding-right: 28px; }}
    QLineEdit:hover, QComboBox:hover {{ border-color: {rgba(p.falls, 0.38)}; }}
    QLineEdit:focus, QComboBox:focus {{ border: 1px solid {p.falls}; background-color: {fill_hover}; }}
    QLineEdit:disabled, QComboBox:disabled {{ color: {rgba(p.quiet, 0.72)}; background-color: {rgba(p.quiet, 0.06)}; }}
    QLineEdit[flat="true"] {{
        background: transparent;
        border: none;
        padding: 0px;
        color: {p.ink};
    }}
    QLineEdit[flat="true"]:focus {{ border: none; background: transparent; }}
    QComboBox::drop-down {{ border: none; width: 22px; }}
    QComboBox QAbstractItemView {{
        background-color: {p.surface_strong};
        color: {p.ink};
        border: 1px solid {stroke};
        border-radius: 8px;
        selection-background-color: {rgba(p.falls, 0.22)};
        selection-color: {p.ink};
        outline: 0;
        padding: 4px;
    }}

    QListWidget {{
        background-color: {fill};
        border: 1px solid {line};
        border-radius: 10px;
        padding: 4px;
        color: {p.ink};
        outline: 0;
    }}
    QListWidget:focus {{ border: 1px solid {p.falls}; }}
    QListWidget::item {{ padding: 6px 8px; border-radius: 7px; }}
    QListWidget::item:selected {{ background-color: {rgba(p.falls, 0.20)}; color: {p.ink}; }}
    QListWidget::item:hover {{ background-color: {fill_hover}; }}

    QPushButton {{
        border: none;
        outline: none;
        background: transparent;
        color: {p.ink};
    }}
    QPushButton[wstyle="primary"] {{
        background-color: {p.falls};
        color: {p.on_falls};
        border: 1px solid transparent;
        border-radius: 16px;
        padding: 0px 15px;
        min-height: 30px;
        font-weight: 600;
        font-size: 12.5px;
    }}
    QPushButton[wstyle="primary"]:hover {{ background-color: {rgba(p.falls, 0.90)}; }}
    QPushButton[wstyle="primary"]:pressed {{ background-color: {rgba(p.falls, 0.80)}; }}
    QPushButton[wstyle="primary"]:focus {{ border: 1px solid {rgba(p.on_falls, 0.65)}; }}
    QPushButton[wstyle="primary"]:disabled {{ background-color: {rgba(p.falls, 0.35)}; color: {rgba(p.on_falls, 0.72)}; }}

    QPushButton[wstyle="ghost"] {{
        background-color: {fill};
        color: {p.ink};
        border: 1px solid {line};
        border-radius: 16px;
        padding: 0px 14px;
        min-height: 30px;
        font-weight: 500;
        font-size: 12.5px;
    }}
    QPushButton[wstyle="ghost"]:hover {{ background-color: {fill_hover}; border-color: {rgba(p.falls, 0.38)}; }}
    QPushButton[wstyle="ghost"]:pressed {{ background-color: {fill_strong}; }}
    QPushButton[wstyle="ghost"]:focus {{ border: 1px solid {p.falls}; }}
    QPushButton[wstyle="ghost"]:disabled {{ color: {rgba(p.quiet, 0.65)}; border-color: {rgba(p.ink if not p.is_dark else "#A6D4FF", 0.09)}; }}

    QPushButton[wstyle="danger"] {{
        background-color: {rgba(p.danger, 0.10)};
        color: {p.danger};
        border: 1px solid {rgba(p.danger, 0.32)};
        border-radius: 16px;
        padding: 0px 14px;
        min-height: 30px;
        font-weight: 600;
        font-size: 12.5px;
    }}
    QPushButton[wstyle="danger"]:hover {{ background-color: {rgba(p.danger, 0.16)}; }}
    QPushButton[wstyle="danger"]:focus {{ border: 1px solid {p.danger}; }}

    QPushButton[wstyle="quiet"] {{
        background: transparent;
        color: {p.quiet};
        border: 1px solid transparent;
        border-radius: 12px;
        padding: 0px 8px;
        min-height: 24px;
        font-weight: 500;
        font-size: 12px;
    }}
    QPushButton[wstyle="quiet"]:hover {{ color: {p.ink}; background-color: {fill}; }}
    QPushButton[wstyle="quiet"]:focus {{ border: 1px solid {p.falls}; }}

    QScrollArea {{ background: transparent; border: none; }}
    QScrollArea > QWidget > QWidget {{ background: transparent; }}
    QScrollBar:vertical {{ background: transparent; width: 8px; margin: 2px; }}
    QScrollBar::handle:vertical {{ background: {rgba(p.quiet, 0.35)}; border-radius: 4px; min-height: 24px; }}
    QScrollBar::handle:vertical:hover {{ background: {rgba(p.quiet, 0.55)}; }}
    QScrollBar::add-line:vertical, QScrollBar::sub-line:vertical {{ height: 0px; background: transparent; }}
    QScrollBar::add-page:vertical, QScrollBar::sub-page:vertical {{ background: transparent; }}
    QScrollBar:horizontal {{ background: transparent; height: 8px; margin: 2px; }}
    QScrollBar::handle:horizontal {{ background: {rgba(p.quiet, 0.35)}; border-radius: 4px; min-width: 24px; }}
    QScrollBar::add-line:horizontal, QScrollBar::sub-line:horizontal {{ width: 0px; background: transparent; }}

    QDialog {{ background-color: {p.ground}; }}
    QMenu {{
        background-color: {p.surface_strong};
        color: {p.ink};
        border: 1px solid {stroke};
        border-radius: 10px;
        padding: 6px;
    }}
    QMenu::item {{ padding: 7px 16px; border-radius: 6px; }}
    QMenu::item:selected {{ background-color: {rgba(p.falls, 0.20)}; }}
    QSplitter::handle {{ background: transparent; }}
    """


def _application_palette():
    from PySide6.QtGui import QPalette

    p = theme().palette
    pal = QPalette()
    pal.setColor(QPalette.ColorRole.Window, QColor(p.ground))
    pal.setColor(QPalette.ColorRole.WindowText, QColor(p.ink))
    pal.setColor(QPalette.ColorRole.Base, QColor(p.surface))
    pal.setColor(QPalette.ColorRole.AlternateBase, QColor(p.surface_strong))
    pal.setColor(QPalette.ColorRole.ToolTipBase, QColor(p.surface_strong))
    pal.setColor(QPalette.ColorRole.ToolTipText, QColor(p.ink))
    pal.setColor(QPalette.ColorRole.Text, QColor(p.ink))
    pal.setColor(QPalette.ColorRole.Button, QColor(p.surface))
    pal.setColor(QPalette.ColorRole.ButtonText, QColor(p.ink))
    pal.setColor(QPalette.ColorRole.BrightText, QColor(p.danger))
    pal.setColor(QPalette.ColorRole.Highlight, QColor(p.falls))
    pal.setColor(QPalette.ColorRole.HighlightedText, QColor(p.on_falls))
    pal.setColor(QPalette.ColorRole.PlaceholderText, qcolor(p.quiet, 0.72))
    pal.setColor(QPalette.ColorRole.Link, QColor(p.falls))
    disabled = QColor(p.quiet)
    disabled.setAlphaF(0.55)
    pal.setColor(QPalette.ColorGroup.Disabled, QPalette.ColorRole.Text, disabled)
    pal.setColor(QPalette.ColorGroup.Disabled, QPalette.ColorRole.ButtonText, disabled)
    pal.setColor(QPalette.ColorGroup.Disabled, QPalette.ColorRole.WindowText, disabled)
    return pal


def apply_app_theme(app: Optional[QApplication] = None) -> None:
    app = app or QApplication.instance()
    if app is None:
        return
    try:
        app.setStyle("Fusion")
    except Exception:
        pass
    try:
        app.setFont(theme().font(13, 400, "sans"))
    except Exception:
        pass
    try:
        app.setPalette(_application_palette())
    except Exception:
        pass
    app.setStyleSheet(qss())


def tone(widget: QWidget, name: str) -> None:
    if widget.property("tone") != name:
        widget.setProperty("tone", name)
        try:
            widget.style().unpolish(widget)
            widget.style().polish(widget)
        except Exception:
            pass
