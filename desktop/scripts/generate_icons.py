#!/usr/bin/env python3
"""Render the Highwind icon to PNGs for packaging (offscreen, no display needed)."""

import os
import sys
from pathlib import Path

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
DESKTOP = Path(__file__).resolve().parents[1]
if str(DESKTOP) not in sys.path:
    sys.path.insert(0, str(DESKTOP))


def main() -> int:
    out_dir = Path(sys.argv[1]) if len(sys.argv) > 1 else DESKTOP / "build" / "icons"
    out_dir.mkdir(parents=True, exist_ok=True)
    from PySide6.QtGui import QGuiApplication

    app = QGuiApplication.instance() or QGuiApplication(["generate-icons"])
    from windwake_desktop.ui.icons import windwake_pixmap

    for size in (16, 24, 32, 48, 64, 128, 256, 512):
        pixmap = windwake_pixmap(size, 1.0)
        target = out_dir / f"windwake-{size}.png"
        if not pixmap.save(str(target), "PNG"):
            print(f"failed to write {target}", file=sys.stderr)
            return 1
    (out_dir / "windwake.png").write_bytes((out_dir / "windwake-256.png").read_bytes())
    print(f"wrote Highwind icons to {out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
