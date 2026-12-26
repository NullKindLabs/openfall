"""Entry point: `python -m windwake_desktop` (also usable as a PyInstaller script)."""

if __package__ in (None, ""):
    import os
    import sys

    sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from windwake_desktop.cli import main

if __name__ == "__main__":
    raise SystemExit(main())
