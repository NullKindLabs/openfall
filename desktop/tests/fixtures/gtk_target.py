#!/usr/bin/env python3
"""Small real GTK4 window used by the Linux AT-SPI integration tests.

It exposes a status label, two entries, a password entry, a check box and
buttons that change the window's accessibility tree. Nothing here is used by
the shipped app; tests launch it as an ordinary desktop app.
"""

import sys

import gi

gi.require_version("Gtk", "4.0")
from gi.repository import Gtk, GLib


class TargetWindow(Gtk.ApplicationWindow):
    def __init__(self, app):
        super().__init__(application=app, title="Windwake Desktop Target")
        self.set_default_size(460, 340)
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        box.set_margin_top(12)
        box.set_margin_bottom(12)
        box.set_margin_start(12)
        box.set_margin_end(12)

        self.status = Gtk.Label(label="Status: idle")
        self.status.update_property([Gtk.AccessibleProperty.LABEL], ["Status: idle"])

        self.search = Gtk.Entry()
        self.search.update_property([Gtk.AccessibleProperty.LABEL], ["Search"])
        self.search.update_property([Gtk.AccessibleProperty.PLACEHOLDER], ["Type a query"])

        self.note = Gtk.Entry()
        self.note.update_property([Gtk.AccessibleProperty.LABEL], ["Note"])

        self.password = Gtk.PasswordEntry()
        self.password.update_property([Gtk.AccessibleProperty.LABEL], ["Account password"])

        self.press_button = Gtk.Button(label="Press Me")
        self.press_button.connect("clicked", self.on_press)

        self.check = Gtk.CheckButton(label="Enable beta")
        self.check.connect("toggled", self.on_toggle)

        self.swap_button = Gtk.Button(label="Rename Me")
        self.swap_button.connect("clicked", self.on_swap)

        self.close_button = Gtk.Button(label="Remove Send")
        self.close_button.connect("clicked", self.on_remove)

        for widget in (
            self.status,
            self.search,
            self.note,
            self.password,
            self.press_button,
            self.check,
            self.swap_button,
            self.close_button,
        ):
            box.append(widget)
        self.set_child(box)
        self.clicks = 0

    def on_press(self, _button):
        self.clicks += 1
        text = f"Status: pressed {self.clicks}"
        self.status.set_label(text)
        self.status.update_property([Gtk.AccessibleProperty.LABEL], [text])

    def on_toggle(self, button):
        state = "on" if button.get_active() else "off"
        text = f"Status: beta {state}"
        self.status.set_label(text)
        self.status.update_property([Gtk.AccessibleProperty.LABEL], [text])

    def on_swap(self, _button):
        self.press_button.set_label("Send")
        self.press_button.update_property([Gtk.AccessibleProperty.LABEL], ["Send"])

    def on_remove(self, _button):
        parent = self.close_button.get_parent()
        if parent is not None:
            parent.remove(self.close_button)


class TargetApp(Gtk.Application):
    def __init__(self):
        super().__init__(application_id="dev.nullkindlabs.windwake.target")

    def do_activate(self):
        self.window = TargetWindow(self)
        self.window.present()


if __name__ == "__main__":
    app = TargetApp()
    app.run([sys.argv[0]])
