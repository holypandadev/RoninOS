"""An ordinary GTK 3 window: a label, a button and a text field. Its id is "square-icon", as its icon's."""
import gi
gi.require_version("Gtk", "3.0")
from gi.repository import GLib, Gtk

GLib.set_prgname("square-icon")
window = Gtk.Window(title="GTK 3 window")
window.set_default_size(700, 500)
box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12, margin=24)
for widget in (Gtk.Label(label="Text of a GTK 3 app"), Gtk.Button(label="A button"), Gtk.Entry(text="A field")):
    box.add(widget)
window.add(box)
window.show_all()
Gtk.main()
