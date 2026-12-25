"""Qt application bootstrap: Home window, compact bar, tray and settings."""

from __future__ import annotations

import sys
from typing import Optional

from PySide6.QtCore import QEvent, QObject, QTimer, Qt
from PySide6.QtGui import QAction, QKeySequence, QShortcut
from PySide6.QtWidgets import QApplication, QMenu, QSystemTrayIcon

from .controller import AppController
from .home_window import HomeWindow
from .icons import windwake_icon
from .quick_bar import QuickBarWindow
from .settings_dialog import SettingsDialog
from .theme import apply_app_theme, theme


def create_application(argv: Optional[list[str]] = None) -> QApplication:
    app = QApplication.instance()
    if app is None:
        app = QApplication(list(argv or sys.argv))
    app.setApplicationName("Windwake")
    app.setApplicationDisplayName("Windwake")
    app.setOrganizationName("NullKindLabs")
    app.setDesktopFileName("windwake")
    app.setWindowIcon(windwake_icon())
    app.setQuitOnLastWindowClosed(False)
    apply_app_theme(app)
    theme()
    return app


class _WindowLifecycle(QObject):
    def __init__(self, app: QApplication, controller: AppController, home: HomeWindow, tray: Optional[QSystemTrayIcon]) -> None:
        super().__init__(home)
        self._app = app
        self._controller = controller
        self._home = home
        self._tray = tray
        self._shutting_down = False
        self._tray_notice_shown = False
        home.installEventFilter(self)

    def shutdown(self) -> None:
        if self._shutting_down:
            return
        self._shutting_down = True
        try:
            self._controller.shutdown()
        except Exception:
            pass
        if self._tray is not None:
            try:
                self._tray.hide()
            except Exception:
                pass
        self._app.quit()

    def eventFilter(self, obj, event) -> bool:  # noqa: N802
        if obj is self._home and event.type() == QEvent.Type.Close:
            if self._tray is not None and self._tray.isVisible() and not self._shutting_down:
                event.ignore()
                self._home.hide()
                if not self._tray_notice_shown:
                    self._tray_notice_shown = True
                    try:
                        self._tray.showMessage("Windwake is still running", "Use the tray icon or Ctrl+Alt+Space to open the bar.", windwake_icon(), 3500)
                    except Exception:
                        pass
                return True
            self.shutdown()
            return True
        return super().eventFilter(obj, event)


def _make_tray(app: QApplication, controller: AppController, home: HomeWindow, bar: QuickBarWindow, open_settings):
    if not QSystemTrayIcon.isSystemTrayAvailable():
        return None
    tray = QSystemTrayIcon(windwake_icon(), home)
    tray.setToolTip("Windwake")
    menu = QMenu(home)
    show_action = QAction("Show Windwake", menu)
    show_action.triggered.connect(lambda: (home.show(), home.raise_(), home.activateWindow()))
    bar_action = QAction("Open the bar", menu)
    bar_action.triggered.connect(bar.toggle)
    settings_action = QAction("Settings…", menu)
    settings_action.triggered.connect(lambda: open_settings(""))
    quit_action = QAction("Quit Windwake", menu)
    menu.addAction(show_action)
    menu.addAction(bar_action)
    menu.addAction(settings_action)
    menu.addSeparator()
    menu.addAction(quit_action)
    tray.setContextMenu(menu)
    tray.activated.connect(lambda reason: (home.show(), home.raise_(), home.activateWindow()) if reason == QSystemTrayIcon.ActivationReason.Trigger else None)
    tray.show()
    return tray, menu, quit_action


def run(argv: Optional[list[str]] = None) -> int:
    app = create_application(argv)
    controller = AppController()
    home = HomeWindow(controller)
    bar = QuickBarWindow(controller)

    settings_holder: dict[str, Optional[SettingsDialog]] = {"dialog": None}

    def open_settings(page: str = "") -> None:
        dialog = settings_holder["dialog"]
        if dialog is None:
            dialog = SettingsDialog(controller, page or "general", home)
            settings_holder["dialog"] = dialog
        else:
            dialog.select_page(page or dialog._page)
        dialog.show()
        dialog.raise_()
        dialog.activateWindow()

    home.openSettingsRequested.connect(open_settings)
    bar.openSettingsRequested.connect(open_settings)
    controller.barToggleRequested.connect(bar.toggle)

    # Window-scoped shortcuts make Ctrl+Alt+Space work while any Windwake window is focused,
    # even on Wayland where global shortcuts require an explicit portal bind.
    shortcuts = []
    for window in (home, bar):
        shortcut = QShortcut(QKeySequence("Ctrl+Alt+Space"), window)
        shortcut.setContext(Qt.ShortcutContext.WindowShortcut)
        shortcut.activated.connect(bar.toggle)
        shortcuts.append(shortcut)
    close_home = QShortcut(QKeySequence("Ctrl+W"), home)
    close_home.setContext(Qt.ShortcutContext.WindowShortcut)
    close_home.activated.connect(home.close)
    quit_shortcut = QShortcut(QKeySequence("Ctrl+Q"), home)
    quit_shortcut.setContext(Qt.ShortcutContext.ApplicationShortcut)
    shortcuts.extend([close_home, quit_shortcut])

    tray_bundle = _make_tray(app, controller, home, bar, open_settings)
    tray = None
    tray_menu = None
    if tray_bundle is not None:
        tray, tray_menu, quit_action = tray_bundle
    else:
        quit_action = None
    lifecycle = _WindowLifecycle(app, controller, home, tray)
    if quit_action is not None:
        quit_action.triggered.connect(lifecycle.shutdown)
    quit_shortcut.activated.connect(lifecycle.shutdown)
    app.aboutToQuit.connect(lifecycle.shutdown)

    home.show()
    home.raise_()
    home.activateWindow()
    return int(app.exec())
