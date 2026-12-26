"""Custom-painted Airflow widgets and small UI building blocks."""

from __future__ import annotations

import math
from typing import Optional

from PySide6.QtCore import QElapsedTimer, QPointF, QRectF, QSize, Qt, QTimer, Signal
from PySide6.QtGui import (
    QBrush,
    QColor,
    QFont,
    QLinearGradient,
    QPainter,
    QPainterPath,
    QPen,
    QRadialGradient,
)
from PySide6.QtWidgets import (
    QAbstractButton,
    QComboBox,
    QFrame,
    QHBoxLayout,
    QLabel,
    QPushButton,
    QSizePolicy,
    QVBoxLayout,
    QWidget,
)

from ..core.task_phase import PhaseKind, TaskPhase
from .icons import paint_glyph, paint_windwake, windwake_pixmap
from .theme import qcolor, theme


def set_tone(widget: QWidget, name: str) -> None:
    if widget.property("tone") != name:
        widget.setProperty("tone", name)
        try:
            widget.style().unpolish(widget)
            widget.style().polish(widget)
        except Exception:
            pass
        widget.update()


class AirflowBackdrop(QWidget):
    """Calm Airflow vertical gradient with a restrained top sheen."""

    def __init__(self, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, True)
        theme().changed.connect(self.update)

    def paintEvent(self, event) -> None:  # noqa: N802
        painter = QPainter(self)
        try:
            painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
            p = theme().palette
            rect = QRectF(self.rect())
            gradient = QLinearGradient(rect.topLeft(), rect.bottomLeft())
            gradient.setColorAt(0.0, QColor(p.ground_top))
            gradient.setColorAt(0.39, QColor(p.ground_mid))
            gradient.setColorAt(0.85, QColor(p.ground_bottom))
            gradient.setColorAt(1.0, QColor(p.ground_bottom))
            painter.fillRect(rect, gradient)
            sheen = QColor(p.falls)
            sheen.setAlphaF(0.14 if p.is_dark else 0.08)
            radius = max(420.0, rect.width() * 0.65)
            radial = QRadialGradient(QPointF(rect.center().x(), rect.top()), radius)
            radial.setColorAt(0.0, sheen)
            radial.setColorAt(1.0, QColor(sheen.red(), sheen.green(), sheen.blue(), 0))
            painter.fillRect(rect, radial)
        finally:
            painter.end()


class WindwakeIconWidget(QWidget):
    def __init__(self, size: int = 26, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._size = size
        self.setFixedSize(size, size)
        theme().changed.connect(self.update)

    def paintEvent(self, event) -> None:  # noqa: N802
        painter = QPainter(self)
        try:
            paint_windwake(painter, QRectF(0, 0, self._size, self._size))
        finally:
            painter.end()


class AirflowRibbon(QWidget):
    """56-strand Windwake Airflow ribbon; animates only while listening."""

    STRANDS = 56

    def __init__(self, height: int = 104, compact: bool = False, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._live = False
        self._level = 0.0
        self._compact = compact
        self.setFixedHeight(height)
        self.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)
        self._clock = QElapsedTimer()
        self._timer = QTimer(self)
        self._timer.setInterval(33)
        self._timer.timeout.connect(self._tick)
        theme().changed.connect(self._sync)

    def set_live(self, live: bool) -> None:
        if self._live != live:
            self._live = live
            self._sync()

    def set_level(self, level: float) -> None:
        self._level = max(0.0, min(1.0, float(level)))
        if self._live:
            self.update()

    def set_compact(self, compact: bool) -> None:
        self._compact = compact
        self.update()

    def _tick(self) -> None:
        if self.isVisible() and self._live and not theme().reduce_motion:
            self.update()

    def _sync(self) -> None:
        t = theme()
        if self._live and not t.reduce_motion and self.isVisible():
            if not self._clock.isValid():
                self._clock.start()
            if not self._timer.isActive():
                self._timer.start()
        else:
            self._timer.stop()
            self._clock.invalidate()
        self.update()

    def showEvent(self, event) -> None:  # noqa: N802
        super().showEvent(event)
        self._sync()

    def hideEvent(self, event) -> None:  # noqa: N802
        super().hideEvent(event)
        self._timer.stop()

    def paintEvent(self, event) -> None:  # noqa: N802
        painter = QPainter(self)
        try:
            painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
            t = theme()
            p = t.palette
            w, h = float(self.width()), float(self.height())
            if w <= 2 or h <= 2:
                return
            animate = self._live and not t.reduce_motion
            phase = (self._clock.elapsed() / 1000.0) if (animate and self._clock.isValid()) else 0.0
            energy = (0.46 + min(1.0, max(0.0, self._level)) * 0.68) if self._live else (0.28 if self._compact else 0.42)
            sx = w / 560.0
            sy = h / 124.0
            gradient = QLinearGradient(0, 0, w, 0)
            stops = p.ribbon
            gradient.setColorAt(0.0, QColor(stops[0]))
            gradient.setColorAt(0.36, QColor(stops[1]))
            gradient.setColorAt(0.61, QColor(stops[2]))
            gradient.setColorAt(1.0, QColor(stops[3]))
            if p.is_dark:
                base_opacity = 0.56 if self._live else 0.30
            else:
                base_opacity = 0.54 if self._live else 0.34
            line_width = 0.85 if self._compact else 0.95
            drift_a = math.sin(phase * 2.1) * 5.0
            drift_b = math.cos(phase * 1.55) * 4.5
            y_scale = energy
            for index in range(self.STRANDS):
                k = index / float(self.STRANDS - 1)
                wave = math.sin(phase * 2.6 + k * 2.4) * (6.0 * energy) if self._live else 0.0
                path = QPainterPath()
                path.moveTo(-10.0 * sx, (67.0 + 12.0 * k) * sy)
                path.cubicTo(
                    85.0 * sx, (68.0 - 56.0 * k * y_scale + drift_a + wave) * sy,
                    132.0 * sx, (67.0 + 72.0 * k * y_scale - drift_b) * sy,
                    203.0 * sx, (63.0 - 23.0 * k * y_scale + wave * 0.4) * sy,
                )
                path.cubicTo(
                    265.0 * sx, (62.0 - 113.0 * (1.0 - k) * y_scale - drift_a) * sy,
                    282.0 * sx, (65.0 + 103.0 * k * y_scale + drift_b) * sy,
                    347.0 * sx, (60.0 - 20.0 * k * y_scale - wave * 0.35) * sy,
                )
                path.cubicTo(
                    421.0 * sx, (55.0 - 62.0 * k * y_scale + drift_b * 0.7) * sy,
                    452.0 * sx, (60.0 + 72.0 * (1.0 - k) * y_scale - drift_a * 0.7) * sy,
                    570.0 * sx, (54.0 + 16.0 * k) * sy,
                )
                alpha = base_opacity * (0.45 + 0.55 * math.sin(k * math.pi))
                pen = QPen(QBrush(gradient), line_width)
                pen.setCapStyle(Qt.PenCapStyle.RoundCap)
                painter.save()
                painter.setOpacity(max(0.0, min(1.0, alpha)))
                painter.setPen(pen)
                painter.setBrush(Qt.BrushStyle.NoBrush)
                painter.drawPath(path)
                painter.restore()
        finally:
            painter.end()


class AirflowProgressLine(QWidget):
    """Indeterminate beam; never invents completion percentages."""

    def __init__(self, height: int = 3, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._active = True
        self.setFixedHeight(height)
        self.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)
        self._clock = QElapsedTimer()
        self._clock.start()
        self._timer = QTimer(self)
        self._timer.setInterval(33)
        self._timer.timeout.connect(self._tick)
        theme().changed.connect(self._sync)
        self._sync()

    def set_active(self, active: bool) -> None:
        if self._active != active:
            self._active = active
            self._sync()

    def _tick(self) -> None:
        if self._active and self.isVisible() and not theme().reduce_motion:
            self.update()

    def _sync(self) -> None:
        if self._active and not theme().reduce_motion and self.isVisible():
            if not self._timer.isActive():
                self._timer.start()
        else:
            self._timer.stop()
        self.update()

    def showEvent(self, event) -> None:  # noqa: N802
        super().showEvent(event)
        self._sync()

    def hideEvent(self, event) -> None:  # noqa: N802
        super().hideEvent(event)
        self._timer.stop()

    def paintEvent(self, event) -> None:  # noqa: N802
        painter = QPainter(self)
        try:
            painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
            t = theme()
            p = t.palette
            w, h = float(self.width()), float(self.height())
            if w <= 1:
                return
            radius = h / 2.0
            painter.setPen(Qt.PenStyle.NoPen)
            painter.setBrush(qcolor("#A6D4FF" if p.is_dark else "#244669", 0.15))
            painter.drawRoundedRect(QRectF(0, 0, w, h), radius, radius)
            gradient = QLinearGradient(0, 0, w, 0)
            gradient.setColorAt(0.0, QColor(p.ribbon[0]))
            gradient.setColorAt(0.55, QColor(p.ribbon[1]))
            gradient.setColorAt(1.0, QColor(p.ribbon[3]))
            painter.setBrush(QBrush(gradient))
            if t.reduce_motion or not self._active:
                seg = w * 0.42
                painter.drawRoundedRect(QRectF((w - seg) / 2, 0, seg, h), radius, radius)
            else:
                period = 1650.0
                phase = (self._clock.elapsed() % period) / period
                seg = max(48.0, w * 0.34)
                x = -seg + (w + seg) * 0.5 * (1.0 - math.cos(phase * math.pi))
                painter.save()
                painter.setClipRect(QRectF(0, 0, w, h))
                painter.drawRoundedRect(QRectF(x, 0, seg, h), radius, radius)
                painter.restore()
        finally:
            painter.end()


class AirflowWaveBadge(QWidget):
    REST = (0.34, 0.72, 1.0, 0.46, 0.78, 0.30)

    def __init__(self, height: int = 14, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._height = height
        self._live = False
        self._level = 0.0
        self.setFixedSize(22, height)
        self._clock = QElapsedTimer()
        self._timer = QTimer(self)
        self._timer.setInterval(42)
        self._timer.timeout.connect(self._tick)
        theme().changed.connect(self._sync)

    def set_live(self, live: bool, level: float = 0.4) -> None:
        self._live = live
        self._level = level
        self._sync()

    def _sync(self) -> None:
        if self._live and not theme().reduce_motion:
            if not self._clock.isValid():
                self._clock.start()
            self._timer.start()
        else:
            self._timer.stop()
        self.update()

    def _tick(self) -> None:
        if self._live and self.isVisible() and not theme().reduce_motion:
            self.update()

    def paintEvent(self, event) -> None:  # noqa: N802
        painter = QPainter(self)
        try:
            painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
            color = qcolor(theme().palette.falls)
            painter.setPen(Qt.PenStyle.NoPen)
            painter.setBrush(color)
            t = self._clock.elapsed() / 1000.0 if self._clock.isValid() and self._live else 0.0
            energy = max(0.38, min(1.0, self._level * 1.45 + 0.38)) if self._live else 0.48
            width = 2.2
            gap = 2.2
            total = 6 * width + 5 * gap
            x = (self.width() - total) / 2
            for idx, ratio in enumerate(self.REST):
                wobble = (0.62 + 0.38 * abs(math.sin(t * 5.2 + idx * 0.85))) if (self._live and not theme().reduce_motion) else 1.0
                h = max(3.0, self._height * ratio * energy * wobble)
                y = (self._height - h) / 2
                painter.drawRoundedRect(QRectF(x, y, width, h), 1.1, 1.1)
                x += width + gap
        finally:
            painter.end()


class _PhaseIndicator(QWidget):
    REST = (0.34, 0.72, 1.0, 0.46, 0.78, 0.30)

    def __init__(self, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._phase = TaskPhase.idle()
        self._paused = False
        self.setFixedSize(16, 16)
        self._clock = QElapsedTimer()
        self._timer = QTimer(self)
        self._timer.setInterval(42)
        self._timer.timeout.connect(self._tick)
        theme().changed.connect(self._sync)

    def _sync(self) -> None:
        live = (not self._paused) and self._phase.kind == PhaseKind.LISTENING
        if live and not theme().reduce_motion and self.isVisible():
            if not self._clock.isValid():
                self._clock.start()
            if not self._timer.isActive():
                self._timer.start()
        else:
            self._timer.stop()
            self._clock.invalidate()
        self.update()

    def _tick(self) -> None:
        if self.isVisible() and not self._paused and self._phase.kind == PhaseKind.LISTENING and not theme().reduce_motion:
            self.update()

    def showEvent(self, event) -> None:  # noqa: N802
        super().showEvent(event)
        self._sync()

    def hideEvent(self, event) -> None:  # noqa: N802
        super().hideEvent(event)
        self._timer.stop()

    def set_state(self, phase: TaskPhase, paused: bool) -> None:
        self._phase = phase
        self._paused = paused
        self._sync()

    def paintEvent(self, event) -> None:  # noqa: N802
        painter = QPainter(self)
        try:
            painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
            p = theme().palette
            if self._paused:
                color = qcolor(p.amber)
                paint_glyph(painter, "pause", QRectF(2, 2, 12, 12), color, stroke=1.5)
                return
            phase = self._phase
            token = phase.tint
            color = qcolor({"falls": p.falls, "amber": p.amber, "moss": p.moss, "danger": p.danger, "quiet": p.quiet}.get(token, p.quiet))
            if phase.kind == PhaseKind.LISTENING:
                painter.setPen(Qt.PenStyle.NoPen)
                painter.setBrush(color)
                animate = (not theme().reduce_motion) and self._clock.isValid()
                t = (self._clock.elapsed() / 1000.0) if animate else 0.0
                for idx, ratio in enumerate(self.REST):
                    wobble = (0.58 + 0.42 * abs(math.sin(t * 5.2 + idx * 0.85))) if animate else 1.0
                    h = max(3.0, 12.0 * ratio * wobble)
                    x = 1.5 + idx * 2.3
                    painter.drawRoundedRect(QRectF(x, 8 - h / 2, 1.8, h), 0.9, 0.9)
                return
            if phase.kind in (PhaseKind.IDLE, PhaseKind.TYPING, PhaseKind.CANCELLED, PhaseKind.PREPARING, PhaseKind.TRANSCRIBING, PhaseKind.ACTING):
                painter.setPen(Qt.PenStyle.NoPen)
                painter.setBrush(color)
                radius = 3.0 if phase.kind in (PhaseKind.IDLE, PhaseKind.TYPING, PhaseKind.CANCELLED) else 3.3
                painter.drawEllipse(QPointF(8, 8), radius, radius)
                if phase.kind in (PhaseKind.PREPARING, PhaseKind.TRANSCRIBING, PhaseKind.ACTING):
                    halo = QColor(color)
                    halo.setAlphaF(0.22)
                    painter.setBrush(halo)
                    painter.drawEllipse(QPointF(8, 8), 6.3, 6.3)
                return
            glyph = {"hand": "hand", "question": "question", "check": "check", "warning": "warning", "stop": "stop"}.get(phase.symbol, "dot")
            paint_glyph(painter, glyph, QRectF(1.5, 1.5, 13, 13), color, stroke=1.6)
        finally:
            painter.end()


class StateBadge(QFrame):
    """Status pill combining shape, label and optional honest source."""

    def __init__(self, shows_source: bool = False, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._shows_source = shows_source
        self._phase = TaskPhase.idle()
        self._paused = False
        self.setObjectName("stateBadge")
        layout = QHBoxLayout(self)
        layout.setContentsMargins(9, 3, 10, 3)
        layout.setSpacing(6)
        self._indicator = _PhaseIndicator(self)
        self._label = QLabel("Ready", self)
        self._label.setFont(theme().font(11.5, 600))
        self._dot = QLabel("·", self)
        self._source = QLabel("", self)
        self._source.setFont(theme().font(11, 500))
        layout.addWidget(self._indicator)
        layout.addWidget(self._label)
        layout.addWidget(self._dot)
        layout.addWidget(self._source)
        self._dot.hide()
        self._source.hide()
        self.setSizePolicy(QSizePolicy.Policy.Maximum, QSizePolicy.Policy.Fixed)
        self.set_state(TaskPhase.idle())
        theme().changed.connect(lambda: self.set_state(self._phase, self._paused))

    def set_state(self, phase: TaskPhase, paused: bool = False) -> None:
        self._phase = phase
        self._paused = paused
        p = theme().palette
        if paused:
            badge = "Paused"
            hex_color = p.amber
            show_source = False
        else:
            badge = phase.badge_text
            hex_color = {
                "falls": p.falls,
                "amber": p.amber,
                "moss": p.moss,
                "danger": p.danger,
                "quiet": p.quiet,
            }.get(phase.tint, p.quiet)
            show_source = self._shows_source and phase.kind != PhaseKind.IDLE and (bool(phase.source.short_label))
        self._indicator.set_state(phase, paused)
        self._label.setText(badge)
        self._dot.setVisible(show_source)
        self._source.setVisible(show_source)
        if show_source:
            self._source.setText(phase.source.short_label)
        color = QColor(hex_color)
        self.setStyleSheet(
            f"QFrame#stateBadge {{ background-color: rgba({color.red()}, {color.green()}, {color.blue()}, 11%); "
            f"border: 1px solid rgba({color.red()}, {color.green()}, {color.blue()}, 24%); border-radius: 12px; }}"
        )
        for label in (self._label, self._dot, self._source):
            label.setStyleSheet(f"color: {hex_color}; background: transparent; border: none;")
        self._source.setStyleSheet(f"color: rgba({color.red()}, {color.green()}, {color.blue()}, 86%); background: transparent; border: none;")
        self.adjustSize()


class PillButton(QPushButton):
    def __init__(self, text: str = "", variant: str = "ghost", parent: Optional[QWidget] = None) -> None:
        super().__init__(text, parent)
        self._variant = variant
        self.setProperty("wstyle", variant)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setFont(theme().font(12.5, 600 if variant in ("primary", "danger") else 500))
        self.setAutoDefault(False)
        self.setDefault(False)
        self.setMinimumHeight(30)
        self.setSizePolicy(QSizePolicy.Policy.Maximum, QSizePolicy.Policy.Fixed)
        theme().changed.connect(self._on_theme)

    def _on_theme(self) -> None:
        self.setFont(theme().font(12.5, 600 if self._variant in ("primary", "danger") else 500))

    def set_variant(self, variant: str) -> None:
        self._variant = variant
        self.setProperty("wstyle", variant)
        try:
            self.style().unpolish(self)
            self.style().polish(self)
        except Exception:
            pass
        self._on_theme()
        self.update()


class IconButton(QPushButton):
    def __init__(self, glyph: str, tooltip: str = "", size: int = 30, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._glyph = glyph
        self._size = size
        self._hover = False
        self._pressed = False
        self.setFixedSize(size, size)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setToolTip(tooltip)
        self.setAccessibleName(tooltip)
        self.setFlat(True)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        theme().changed.connect(self.update)

    def set_glyph(self, glyph: str, tooltip: Optional[str] = None) -> None:
        self._glyph = glyph
        if tooltip is not None:
            self.setToolTip(tooltip)
            self.setAccessibleName(tooltip)
        self.update()

    def enterEvent(self, event) -> None:  # noqa: N802
        self._hover = True
        self.update()

    def leaveEvent(self, event) -> None:  # noqa: N802
        self._hover = False
        self.update()

    def paintEvent(self, event) -> None:  # noqa: N802
        painter = QPainter(self)
        try:
            painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
            p = theme().palette
            rect = QRectF(self.rect())
            fill_alpha = 0.16 if (self._pressed or self.isDown()) else (0.12 if self._hover else 0.07)
            line_hex = "#A6D4FF" if p.is_dark else "#244669"
            line_alpha = 0.18 if self._hover else 0.11
            painter.setPen(QPen(qcolor(line_hex, line_alpha), 0.8))
            painter.setBrush(qcolor(p.falls if p.is_dark else "#142C4A", fill_alpha))
            painter.drawEllipse(rect.adjusted(0.6, 0.6, -0.6, -0.6))
            if self.hasFocus():
                pen = QPen(qcolor(p.falls, 0.75), 1.2)
                painter.setPen(pen)
                painter.setBrush(Qt.BrushStyle.NoBrush)
                painter.drawEllipse(rect.adjusted(1.0, 1.0, -1.0, -1.0))
            color = qcolor(p.ink if (self._hover or self._pressed) else p.quiet)
            if not self.isEnabled():
                color = qcolor(p.quiet, 0.4)
            inset = self._size * 0.26
            paint_glyph(painter, self._glyph, rect.adjusted(inset, inset, -inset, -inset), color)
        finally:
            painter.end()


class MicButton(QPushButton):
    def __init__(self, size: int = 38, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._size = size
        self._live = False
        self._hover = False
        self.setFixedSize(size, size)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setFlat(True)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self._clock = QElapsedTimer()
        self._timer = QTimer(self)
        self._timer.setInterval(50)
        self._timer.timeout.connect(self._tick)
        self.set_live(False)
        theme().changed.connect(self.update)

    def set_live(self, live: bool) -> None:
        self._live = live
        self.setAccessibleName("Stop listening" if live else "Listen")
        self.setAccessibleDescription("Stops capturing audio on this computer." if live else "Starts capturing speech locally on this computer.")
        self.setToolTip("Stop listening (microphone live)" if live else "Listen on this computer")
        if live and not theme().reduce_motion:
            if not self._clock.isValid():
                self._clock.start()
            self._timer.start()
        else:
            self._timer.stop()
            self._clock.invalidate()
        self.update()

    def _tick(self) -> None:
        if self._live and self.isVisible() and not theme().reduce_motion:
            self.update()

    def enterEvent(self, event) -> None:  # noqa: N802
        self._hover = True
        self.update()

    def leaveEvent(self, event) -> None:  # noqa: N802
        self._hover = False
        self.update()

    def paintEvent(self, event) -> None:  # noqa: N802
        painter = QPainter(self)
        try:
            painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
            p = theme().palette
            rect = QRectF(self.rect()).adjusted(2.5, 2.5, -2.5, -2.5)
            if self._live and not theme().reduce_motion:
                phase = (self._clock.elapsed() % 1400) / 1400.0
                ripple = QColor(p.falls)
                ripple.setAlphaF(0.26 * (1.0 - phase))
                painter.setPen(Qt.PenStyle.NoPen)
                painter.setBrush(ripple)
                grow = phase * 6.0
                painter.drawEllipse(rect.adjusted(-grow, -grow, grow, grow))
            if self._live:
                painter.setBrush(qcolor(p.falls))
                border = qcolor("#FFFFFF", 0.28)
                icon_color = qcolor(p.on_falls)
            else:
                painter.setBrush(qcolor(p.falls, 0.20 if self._hover else 0.13))
                border = qcolor(p.falls, 0.28)
                icon_color = qcolor(p.falls)
            painter.setPen(QPen(border, 0.9))
            painter.drawEllipse(rect)
            if self.hasFocus():
                painter.setPen(QPen(qcolor(p.falls, 0.85), 1.4))
                painter.setBrush(Qt.BrushStyle.NoBrush)
                painter.drawEllipse(rect.adjusted(-3, -3, 3, 3))
            inset = self._size * 0.28
            paint_glyph(painter, "wave" if self._live else "mic", QRectF(self.rect()).adjusted(inset, inset, -inset, -inset), icon_color, stroke=1.7)
        finally:
            painter.end()


class ToggleSwitch(QAbstractButton):
    def __init__(self, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.setCheckable(True)
        self.setFixedSize(38, 22)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self.toggled.connect(lambda _checked: self.update())
        theme().changed.connect(self.update)

    def paintEvent(self, event) -> None:  # noqa: N802
        painter = QPainter(self)
        try:
            painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
            p = theme().palette
            if not self.isEnabled():
                painter.setOpacity(0.42)
            rect = QRectF(1, 2, self.width() - 2, self.height() - 4)
            radius = rect.height() / 2
            if self.isChecked():
                painter.setPen(Qt.PenStyle.NoPen)
                painter.setBrush(qcolor(p.falls))
            else:
                color = "#142C4A" if not p.is_dark else "#8CC8FF"
                painter.setPen(QPen(qcolor(p.falls if p.is_dark else "#244669", 0.18), 1))
                painter.setBrush(qcolor(color, 0.10 if p.is_dark else 0.10))
            painter.drawRoundedRect(rect, radius, radius)
            knob = 15.0
            x = (rect.right() - knob - 2.0) if self.isChecked() else (rect.left() + 2.0)
            y = rect.top() + (rect.height() - knob) / 2
            painter.setPen(Qt.PenStyle.NoPen)
            painter.setBrush(qcolor(p.on_falls if self.isChecked() else p.quiet))
            painter.drawEllipse(QRectF(x, y, knob, knob))
            if self.hasFocus():
                painter.setPen(QPen(qcolor(p.falls, 0.8), 1.2))
                painter.setBrush(Qt.BrushStyle.NoBrush)
                painter.drawRoundedRect(QRectF(0.5, 1.5, self.width() - 1, self.height() - 3), radius + 1, radius + 1)
        finally:
            painter.end()


class Card(QFrame):
    def __init__(
        self,
        parent: Optional[QWidget] = None,
        *,
        radius: int = 14,
        accent: Optional[str] = None,
        alpha: float = 0.72,
        fill: bool = True,
    ) -> None:
        super().__init__(parent)
        self._radius = radius
        self._accent = accent
        self._alpha = alpha
        self._fill = fill
        self.setObjectName("card")
        theme().changed.connect(self.apply_theme)
        self.apply_theme()

    def set_accent(self, accent: Optional[str]) -> None:
        self._accent = accent
        self.apply_theme()

    def apply_theme(self) -> None:
        p = theme().palette
        if self._accent:
            base = {"falls": p.falls, "amber": p.amber, "danger": p.danger, "moss": p.moss}.get(self._accent, p.falls)
            background = f"rgba({QColor(base).red()}, {QColor(base).green()}, {QColor(base).blue()}, 8%)"
            border = f"rgba({QColor(base).red()}, {QColor(base).green()}, {QColor(base).blue()}, 22%)"
        else:
            background = f"rgba({QColor(p.surface).red()}, {QColor(p.surface).green()}, {QColor(p.surface).blue()}, {round(self._alpha * 100)}%)" if self._fill else "transparent"
            line = "#A6D4FF" if p.is_dark else "#244669"
            border = f"rgba({QColor(line).red()}, {QColor(line).green()}, {QColor(line).blue()}, 15%)"
        self.setStyleSheet(
            f"QFrame#card {{ background-color: {background}; border: 1px solid {border}; border-radius: {self._radius}px; }}"
        )


class Divider(QWidget):
    def __init__(self, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self.setFixedHeight(1)
        self.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)

    def paintEvent(self, event) -> None:  # noqa: N802
        painter = QPainter(self)
        try:
            p = theme().palette
            line = "#A6D4FF" if p.is_dark else "#244669"
            painter.fillRect(self.rect(), qcolor(line, 0.15))
        finally:
            painter.end()


class AirflowComboBox(QComboBox):
    """QComboBox that always renders a crisp Airflow chevron across Qt styles."""

    def __init__(self, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._hover = False
        theme().changed.connect(self.update)

    def enterEvent(self, event) -> None:  # noqa: N802
        self._hover = True
        super().enterEvent(event)
        self.update()

    def leaveEvent(self, event) -> None:  # noqa: N802
        self._hover = False
        super().leaveEvent(event)
        self.update()

    def paintEvent(self, event) -> None:  # noqa: N802
        super().paintEvent(event)
        painter = QPainter(self)
        try:
            p = theme().palette
            color = qcolor(p.ink if (self._hover and self.isEnabled()) else p.quiet, 0.9 if self.isEnabled() else 0.45)
            size = 13.0
            x = self.width() - 21.0
            y = (self.height() - size) / 2.0
            paint_glyph(painter, "chevron-down", QRectF(x, y, size, size), color, stroke=1.7)
        finally:
            painter.end()


class WrapLabel(QLabel):
    """Word-wrapped label that reports wrapped height so scroll areas never squash lines."""

    def hasHeightForWidth(self) -> bool:  # noqa: N802
        return True

    def minimumSizeHint(self) -> QSize:  # noqa: N802
        metrics = self.fontMetrics()
        min_one_line = metrics.height() + 2
        width = self.width()
        if width > 24:
            wrapped = self.heightForWidth(width)
            if wrapped > min_one_line:
                return QSize(0, wrapped)
        return QSize(0, min_one_line)

    def resizeEvent(self, event) -> None:  # noqa: N802
        super().resizeEvent(event)
        if event.size().width() != event.oldSize().width():
            self.updateGeometry()


def make_label(
    text: str = "",
    size: float = 12.5,
    weight: int = 400,
    tone_name: str = "ink",
    *,
    family: str = "sans",
    wrap: bool = False,
    selectable: bool = False,
    parent: Optional[QWidget] = None,
) -> QLabel:
    label = WrapLabel(text, parent) if wrap else QLabel(text, parent)
    label.setFont(theme().font(size, weight, family))
    label.setProperty("tone", tone_name)
    label.setWordWrap(wrap)
    label.setTextFormat(Qt.TextFormat.PlainText)
    if selectable:
        label.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
    if wrap:
        label.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Minimum)
    else:
        label.setSizePolicy(QSizePolicy.Policy.Maximum, QSizePolicy.Policy.Maximum)
    return label
