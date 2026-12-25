"""Vector Highwind icon and line glyphs drawn with QPainter (crisp at any DPI)."""

from __future__ import annotations

import math
from typing import Optional

from PySide6.QtCore import QPointF, QRectF, Qt
from PySide6.QtGui import (
    QBrush,
    QColor,
    QIcon,
    QLinearGradient,
    QPainter,
    QPainterPath,
    QPen,
    QPixmap,
)

from .theme import qcolor

SKY_TOP = "#E5FAFF"
SKY_MID = "#94D9FF"
SKY_BOTTOM = "#5EAAFF"
SUN = "#1348B1"
WAKE = "#1663CA"


def _sun_path(y_shift: float = 0.0) -> QPainterPath:
    path = QPainterPath()
    path.moveTo(23.0, 52.0 + y_shift)
    path.cubicTo(21.9458, 42.4981 + y_shift, 25.4836, 33.0627 + y_shift, 32.525, 26.5961 + y_shift)
    path.cubicTo(39.5664, 20.1295 + y_shift, 49.2682, 17.4062 + y_shift, 58.6462, 19.2638 + y_shift)
    path.cubicTo(68.0242, 21.1214 + y_shift, 75.9554, 27.3375 + y_shift, 80.0, 36.0 + y_shift)
    path.cubicTo(57.0, 26.0 + y_shift, 39.0, 54.0 + y_shift, 23.0, 52.0 + y_shift)
    path.closeSubpath()
    return path


def _wake_path(optical_menu: bool = False) -> QPainterPath:
    path = QPainterPath()
    if optical_menu:
        path.moveTo(10.0, 55.8)
        path.cubicTo(43.0, 70.8, 61.0, 22.0, 90.0, 48.6)
        path.cubicTo(65.0, 40.0, 45.0, 88.2, 10.0, 55.8)
        path.closeSubpath()
        path.moveTo(25.5, 71.8)
        path.cubicTo(50.0, 81.2, 65.5, 49.0, 84.5, 55.6)
        path.cubicTo(66.5, 60.2, 55.8, 92.0, 25.5, 71.8)
        path.closeSubpath()
    else:
        path.moveTo(10.0, 55.0)
        path.cubicTo(43.0, 70.0, 61.0, 21.0, 90.0, 48.0)
        path.cubicTo(65.0, 39.0, 45.0, 88.0, 10.0, 55.0)
        path.closeSubpath()
        path.moveTo(26.0, 71.0)
        path.cubicTo(50.0, 80.0, 65.0, 48.0, 84.0, 55.0)
        path.cubicTo(66.0, 59.0, 56.0, 91.0, 26.0, 71.0)
        path.closeSubpath()
    return path


def paint_windwake(
    painter: QPainter,
    rect: QRectF,
    *,
    monochrome: bool = False,
    color: Optional[QColor] = None,
    small: Optional[bool] = None,
) -> None:
    painter.save()
    painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
    side = min(rect.width(), rect.height())
    body = QRectF(rect.x() + (rect.width() - side) / 2, rect.y() + (rect.height() - side) / 2, side, side)
    if small is None:
        small = side <= 24
    if monochrome:
        ink = color or QColor("#FFFFFF")
        painter.translate(body.x(), body.y())
        scale = side / 82.0
        painter.scale(scale, scale)
        painter.translate(-9.0, -9.0)
        painter.translate(50.0, 50.0)
        painter.scale(0.955, 0.955)
        painter.translate(-50.0, -49.0)
        painter.setPen(Qt.PenStyle.NoPen)
        painter.setBrush(ink)
        painter.drawPath(_sun_path(-1.0))
        painter.drawPath(_wake_path(True))
        painter.restore()
        return

    inset = side * 0.02
    body_rect = body.adjusted(inset, inset, -inset, -inset)
    radius = side * 0.23
    rounded = QPainterPath()
    rounded.addRoundedRect(body_rect, radius, radius)
    gradient = QLinearGradient(
        body_rect.x() + body_rect.width() * 0.30,
        body_rect.y(),
        body_rect.x() + body_rect.width() * 0.65,
        body_rect.y() + body_rect.height(),
    )
    gradient.setColorAt(0.0, QColor(SKY_TOP))
    gradient.setColorAt(0.54, QColor(SKY_MID))
    gradient.setColorAt(1.0, QColor(SKY_BOTTOM))
    painter.setPen(Qt.PenStyle.NoPen)
    painter.setBrush(QBrush(gradient))
    painter.drawPath(rounded)
    painter.setBrush(Qt.BrushStyle.NoBrush)
    painter.setPen(QPen(QColor(255, 255, 255, 85), max(0.75, side * 0.015)))
    painter.drawPath(rounded)

    painter.translate(body.x(), body.y())
    scale = side / 100.0
    painter.scale(scale, scale)
    if small:
        painter.translate(50.0, 50.0)
        painter.scale(1.03, 1.03)
        painter.translate(-50.0, -50.0)
    painter.setPen(Qt.PenStyle.NoPen)
    painter.setBrush(QColor(SUN))
    painter.drawPath(_sun_path(-0.9 if small else 0.0))
    painter.setBrush(QColor(WAKE))
    painter.drawPath(_wake_path(small))
    painter.restore()


def windwake_pixmap(size: int, dpr: float = 1.0, *, monochrome: bool = False, color: Optional[QColor] = None) -> QPixmap:
    pixmap = QPixmap(int(round(size * dpr)), int(round(size * dpr)))
    pixmap.setDevicePixelRatio(dpr)
    pixmap.fill(Qt.GlobalColor.transparent)
    painter = QPainter(pixmap)
    try:
        paint_windwake(painter, QRectF(0, 0, size, size), monochrome=monochrome, color=color)
    finally:
        painter.end()
    return pixmap


def windwake_icon() -> QIcon:
    icon = QIcon()
    for size in (16, 20, 24, 32, 48, 64, 128, 256):
        dpr = 2.0 if size <= 64 else 1.0
        icon.addPixmap(windwake_pixmap(size, dpr))
    return icon


def _normalized(rect: QRectF, pts: list[tuple[float, float]]) -> list[QPointF]:
    # Glyph coordinates are drawn in a 24x24 box.
    scale = min(rect.width(), rect.height()) / 24.0
    ox = rect.x() + (rect.width() - 24.0 * scale) / 2
    oy = rect.y() + (rect.height() - 24.0 * scale) / 2
    return [QPointF(ox + x * scale, oy + y * scale) for x, y in pts]


def paint_glyph(painter: QPainter, name: str, rect: QRectF, color: QColor, stroke: Optional[float] = None) -> None:
    painter.save()
    painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
    scale = min(rect.width(), rect.height()) / 24.0
    width = stroke if stroke is not None else max(1.35, 1.75 * scale)
    pen = QPen(color, width, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap, Qt.PenJoinStyle.RoundJoin)
    painter.setPen(pen)
    painter.setBrush(Qt.BrushStyle.NoBrush)

    def poly(pts: list[tuple[float, float]], close: bool = False) -> None:
        points = _normalized(rect, pts)
        path = QPainterPath(points[0])
        for point in points[1:]:
            path.lineTo(point)
        if close:
            path.closeSubpath()
        painter.drawPath(path)

    def arc(cx: float, cy: float, r: float, start_deg: float, span_deg: float) -> None:
        points = []
        for i in range(25):
            angle = math.radians(start_deg + span_deg * i / 24.0)
            points.append((cx + r * math.cos(angle), cy + r * math.sin(angle)))
        poly(points)

    if name == "gear":
        arc(12, 12, 3.6, 0, 360)
        arc(12, 12, 6.8, 0, 360)
        for i in range(8):
            angle = i * math.pi / 4
            poly([(12 + 6.8 * math.cos(angle), 12 + 6.8 * math.sin(angle)), (12 + 8.8 * math.cos(angle), 12 + 8.8 * math.sin(angle))])
    elif name == "moon":
        path = QPainterPath()
        start_pt = _normalized(rect, [(16.0, 18.2)])[0]
        path.moveTo(start_pt)
        for c1, c2, end_pt in (
            ((10.2, 18.8), (5.4, 14.5), (5.4, 9.3)),
            ((5.4, 5.3), (8.0, 2.6), (11.4, 2.2)),
            ((9.9, 4.3), (9.1, 6.8), (9.1, 9.4)),
            ((9.1, 13.7), (11.9, 16.9), (16.0, 18.2)),
        ):
            p1, p2, p3 = _normalized(rect, [c1, c2, end_pt])
            path.cubicTo(p1, p2, p3)
        path.closeSubpath()
        painter.setBrush(color)
        painter.setPen(Qt.PenStyle.NoPen)
        painter.drawPath(path)
    elif name == "sun":
        painter.setBrush(color)
        painter.setPen(Qt.PenStyle.NoPen)
        center = _normalized(rect, [(12, 12)])[0]
        painter.drawEllipse(center, 3.6 * scale, 3.6 * scale)
        painter.setBrush(Qt.BrushStyle.NoBrush)
        painter.setPen(pen)
        for i in range(8):
            angle = i * math.pi / 4
            poly([(12 + 6.1 * math.cos(angle), 12 + 6.1 * math.sin(angle)), (12 + 8.4 * math.cos(angle), 12 + 8.4 * math.sin(angle))])
    elif name == "half":
        arc(12, 12, 7.2, 0, 360)
        path = QPainterPath()
        pts = _normalized(rect, [(12, 4.8), (12, 19.2)])
        painter.setBrush(color)
        painter.setPen(Qt.PenStyle.NoPen)
        # Right half disc.
        path.moveTo(_normalized(rect, [(12, 4.8)])[0])
        path.arcTo(QRectF(*_clamp_rect(rect, 4.8, 4.8, 7.2, 7.2)), -90, -180)
        path.closeSubpath()
        painter.drawPath(path)
        painter.setBrush(Qt.BrushStyle.NoBrush)
        painter.setPen(pen)
        arc(12, 12, 7.2, 0, 360)
    elif name == "panel":
        poly([(4, 5), (20, 5), (20, 19), (4, 19)], close=True)
        poly([(4, 14), (20, 14)])
        poly([(8, 16.5), (16, 16.5)])
    elif name == "mic":
        rect_capsule = QRectF(*_clamp_rect(rect, 9.0, 3.2, 6.0, 10.4))
        painter.drawRoundedRect(rect_capsule, 3.0 * scale, 3.0 * scale)
        pc = _normalized(rect, [(12, 17.2)])[0]
        arc(12, 11.2, 5.6, 15, 150)
        poly([(12, 17.2), (12, 20.0)])
        poly([(8.8, 20.0), (15.2, 20.0)])
    elif name == "wave":
        for x, h in ((5.0, 5.0), (8.2, 10.0), (11.5, 15.0), (14.8, 9.0), (18.0, 6.0)):
            painter.drawLine(*_normalized(rect, [(x, 12 - h / 2), (x, 12 + h / 2)]))
    elif name == "stop":
        painter.setBrush(color)
        painter.setPen(Qt.PenStyle.NoPen)
        painter.drawRoundedRect(QRectF(*_clamp_rect(rect, 6.0, 6.0, 12.0, 12.0)), 2.0 * scale, 2.0 * scale)
    elif name == "check":
        poly([(5.0, 12.5), (10.0, 17.3), (19.2, 7.0)])
    elif name in ("x", "close"):
        poly([(6.0, 6.0), (18.0, 18.0)])
        poly([(18.0, 6.0), (6.0, 18.0)])
    elif name == "warning":
        poly([(12.0, 3.4), (21.4, 19.6), (2.6, 19.6)], close=True)
        poly([(12.0, 9.4), (12.0, 14.0)])
        p = _normalized(rect, [(12.0, 17.0)])[0]
        painter.setBrush(color)
        painter.setPen(Qt.PenStyle.NoPen)
        painter.drawEllipse(p, 1.1 * scale, 1.1 * scale)
    elif name == "hand":
        painter.drawRoundedRect(QRectF(*_clamp_rect(rect, 7.2, 10.2, 9.6, 9.4)), 2.6 * scale, 2.6 * scale)
        for x, top in ((8.8, 6.0), (11.3, 3.8), (13.8, 4.6), (16.2, 7.0)):
            poly([(x, 10.4), (x, top)])
        poly([(7.2, 13.0), (4.6, 10.8)])
    elif name == "question":
        arc(12, 12, 9.0, 0, 360)
        painter.setFont(_glyph_font(rect, 13.0, bold=True))
        painter.setPen(color)
        painter.drawText(rect, int(Qt.AlignmentFlag.AlignCenter), "?")
    elif name == "ellipsis":
        painter.setBrush(color)
        painter.setPen(Qt.PenStyle.NoPen)
        for x in (6.0, 12.0, 18.0):
            painter.drawEllipse(_normalized(rect, [(x, 12.0)])[0], 1.35 * scale, 1.35 * scale)
    elif name == "cursor":
        poly([(9.0, 5.0), (15.0, 5.0)])
        poly([(9.0, 19.0), (15.0, 19.0)])
        poly([(12.0, 5.0), (12.0, 19.0)])
    elif name == "cycle":
        arc(12, 12, 6.6, -60, 300)
        poly([(14.2, 3.8), (17.6, 5.9), (15.2, 9.2)])
    elif name == "refresh":
        arc(12, 12, 6.4, -40, 300)
        poly([(15.2, 3.4), (18.4, 6.2), (14.6, 8.2)])
    elif name == "search":
        arc(10.5, 10.5, 5.8, 0, 360)
        poly([(15.0, 15.0), (20.0, 20.0)])
    elif name == "chevron-down":
        poly([(6.0, 9.2), (12.0, 15.0), (18.0, 9.2)])
    elif name == "chevron-right":
        poly([(9.2, 6.0), (15.0, 12.0), (9.2, 18.0)])
    elif name == "pause":
        poly([(8.4, 5.5), (8.4, 18.5)])
        poly([(15.6, 5.5), (15.6, 18.5)])
    elif name == "play":
        poly([(7.5, 4.8), (19.0, 12.0), (7.5, 19.2)], close=True)
    elif name == "lock":
        painter.drawRoundedRect(QRectF(*_clamp_rect(rect, 5.4, 10.4, 13.2, 9.6)), 2.2 * scale, 2.2 * scale)
        arc(12, 10.2, 4.0, 180, 180)
    elif name == "arrow-right":
        poly([(4.5, 12.0), (19.0, 12.0)])
        poly([(13.5, 6.5), (19.0, 12.0), (13.5, 17.5)])
    elif name == "dot":
        painter.setBrush(color)
        painter.setPen(Qt.PenStyle.NoPen)
        center = _normalized(rect, [(12.0, 12.0)])[0]
        painter.drawEllipse(center, 3.2 * scale, 3.2 * scale)
    else:
        arc(12, 12, 7.0, 0, 360)
    painter.restore()


def _clamp_rect(rect: QRectF, x: float, y: float, w: float, h: float) -> tuple[float, float, float, float]:
    scale = min(rect.width(), rect.height()) / 24.0
    ox = rect.x() + (rect.width() - 24.0 * scale) / 2
    oy = rect.y() + (rect.height() - 24.0 * scale) / 2
    return (ox + x * scale, oy + y * scale, w * scale, h * scale)


def _glyph_font(rect: QRectF, size: float, bold: bool = False):
    from PySide6.QtGui import QFont

    font = QFont()
    font.setPixelSize(max(8, int(round(size))))
    font.setBold(bold)
    return font


def glyph_pixmap(name: str, color: QColor | str, size: int = 18, dpr: float = 2.0) -> QPixmap:
    pixmap = QPixmap(int(round(size * dpr)), int(round(size * dpr)))
    pixmap.setDevicePixelRatio(dpr)
    pixmap.fill(Qt.GlobalColor.transparent)
    painter = QPainter(pixmap)
    try:
        c = QColor(color) if isinstance(color, str) else color
        paint_glyph(painter, name, QRectF(0, 0, size, size), c)
    finally:
        painter.end()
    return pixmap


def glyph_icon(name: str, color: QColor | str, size: int = 18, disabled_color: Optional[str] = None) -> QIcon:
    icon = QIcon()
    icon.addPixmap(glyph_pixmap(name, color, size, 2.0))
    if disabled_color:
        icon.addPixmap(glyph_pixmap(name, disabled_color, size, 2.0), QIcon.Mode.Disabled)
    return icon
