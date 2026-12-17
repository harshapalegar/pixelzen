"""One synthetic desktop only. The worker uses a private socket for ground truth."""
import json
import os
from pathlib import Path
import socket
import sys
from urllib.parse import unquote, urlsplit

if os.environ.get("ZEN_SPIKE_LAB") != "disposable":
    sys.exit("Run in the disposable test session")

if "--qt" in sys.argv:
    from PyQt6.QtWidgets import QApplication, QLineEdit, QPushButton, QVBoxLayout, QWidget
    qt = QApplication([])
    window = QWidget()
    window.setWindowTitle("Zen Qt fixture")
    layout = QVBoxLayout(window)
    layout.addWidget(QPushButton("Zen press"))
    layout.addWidget(QLineEdit("Zen plain"))
    window.show()
    sys.exit(qt.exec())

import gi
gi.require_version("Gtk", "4.0")
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import Gtk, Gdk, GdkPixbuf, GLib

Gtk.init()
display = Gdk.Display.get_default()
css = Gtk.CssProvider()
css.load_from_data(b"#scene { background: #00ff00; } #overlay { background: #ff00ff; }")
Gtk.StyleContext.add_provider_for_display(display, css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
window = Gtk.Window(title="Zen GTK fixture")
window.set_default_size(540, 420)
overlay = Gtk.Window(title="Zen overlay", decorated=False, transient_for=window)
overlay.set_default_size(160, 100)
panel = Gtk.Box()
panel.set_name("overlay")
overlay.set_child(panel)
form = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
window.set_child(form)
counts = {"presses": 0, "clicks": 0}


def pressed(button):
    counts["presses"] += 1
    form.remove(button)


def clicked(*_):
    counts["clicks"] += 1


def named(widget, label):
    widget.update_property([Gtk.AccessibleProperty.LABEL], [label])
    form.append(widget)
    return widget


named(Gtk.Button(label="Zen press"), "Zen press").connect("clicked", pressed)
named(Gtk.ToggleButton(label="Zen toggle"), "Zen toggle")
entry = named(Gtk.Entry(), "Zen plain")
named(Gtk.PasswordEntry(), "Zen private")
items = Gtk.ListBox()
items.append(Gtk.Label(label="First"))
items.append(Gtk.Label(label="Second"))
form.append(items)
named(Gtk.Button(label="Zen disabled", sensitive=False), "Zen disabled")
target = Gtk.Button(label="Zen click")
target.connect("clicked", clicked)
scene = Gtk.Box()
scene.set_name("scene")
window.present()


def inspect(uri):
    parsed = urlsplit(uri)
    assert parsed.scheme == "file" and not parsed.netloc
    path = Path(unquote(parsed.path))
    pix = GdkPixbuf.Pixbuf.new_from_file(str(path))
    data = pix.get_pixels()
    green = pink = 0
    stride = pix.get_rowstride()
    step = pix.get_n_channels() * 8
    for y in range(0, pix.get_height(), 8):
        for x in range(0, pix.get_width() * pix.get_n_channels(), step):
            i = y * stride + x
            r, g, b = data[i:i+3]
            green += r < 15 and g > 240 and b < 15
            pink += r > 240 and g < 15 and b > 240
    return green > 10 and pink < 2


def handle(request):
    marker = None
    if request == "type":
        window.unfullscreen()
        window.set_child(form)
        window.present()
        entry.set_text("")
        entry.grab_focus()
        display.get_clipboard().set("aé नमस्ते 日本語 🦀")
    elif request == "click":
        window.set_child(target)
        window.fullscreen()
        window.present()
    elif request == "scene":
        window.set_child(scene)
        window.fullscreen()
        window.present()
        overlay.present()
    elif request == "hide":
        overlay.set_visible(False)
    elif request == "show":
        overlay.present()
    elif request.startswith("inspect "):
        marker = inspect(request[8:])
    elif request != "status":
        raise ValueError(request)
    focus = window.get_focus()
    xid = None
    if os.environ["XDG_SESSION_TYPE"] == "x11":
        gi.require_version("GdkX11", "4.0")
        from gi.repository import GdkX11
        xid = GdkX11.X11Surface.get_xid(window.get_surface())
    return dict(counts, pid=os.getpid(), xid=xid, text=entry.get_text(),
                active=window.is_active(), fullscreen=window.is_fullscreen(),
                focused=window.is_active() and focus is not None and
                (focus == entry or focus.is_ancestor(entry)),
                safe_scene=window.get_child() == scene and form.get_root() is None,
                overlay=overlay.get_mapped(), marker=marker)


def serve(listener, _condition):
    with listener.accept()[0] as client:
        client.settimeout(1)
        request = client.makefile("r").readline(4096).strip()
        client.sendall(json.dumps(handle(request)).encode())
    return True


server = socket.socket(socket.AF_UNIX)
server.bind(str(Path(os.environ["XDG_RUNTIME_DIR"]) / "zen-control" / "fixture"))
server.listen(4)
GLib.io_add_watch(server, GLib.PRIORITY_DEFAULT, GLib.IO_IN, serve)
GLib.MainLoop().run()
