"""A plain white window with a text field, to have something still behind the panels."""
import gi
gi.require_version("Gtk", "4.0")
from gi.repository import Gtk


def activate(app):
    window = Gtk.ApplicationWindow(application=app, title="backdrop", default_width=700, default_height=300)
    entry = Gtk.Entry()
    window.set_child(entry)
    window.present()
    entry.grab_focus()


app = Gtk.Application(application_id="org.roninos.test.backdrop")
app.connect("activate", activate)
app.run([])
