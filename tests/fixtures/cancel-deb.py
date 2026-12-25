#!/usr/bin/python3
"""Installs a RoninOS app through the helper as RoninHub does, and asks it to stop.

cancel-deb.py download <package>   once apt has part of the .deb: stopped, and only for whoever asked for it
cancel-deb.py install <package>    once apt has begun to install it: refused, and it ends installed
"""
import glob
import subprocess
import sys

import dbus
import dbus.mainloop.glib
from gi.repository import GLib

when, package = sys.argv[1:]
dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
NAME, PATH = "org.roninos.Hub1", "/org/roninos/Hub1"
bus, other = dbus.SystemBus(), dbus.bus.BusConnection(dbus.bus.BUS_SYSTEM)
hub = dbus.Interface(bus.get_object(NAME, PATH), NAME)
stranger = dbus.Interface(other.get_object(NAME, PATH), NAME)
loop = GLib.MainLoop()
seen = {"can": [], "answers": []}


def cancellable(_job, can):
    seen["can"].append(bool(can))
    if when == "install" and not can:
        seen["answers"].append(bool(hub.Cancel(job)))


def finished(_job, ok, message):
    seen["end"] = (bool(ok), str(message))
    loop.quit()


def poll():
    if not any(glob.glob("/var/cache/apt/archives/partial/%s_*" % package)):
        return True
    # another program of the same person, another person, and then whoever asked for it
    other_user = subprocess.run(["runuser", "-u", "tester", "--", "busctl", "--system", "call", NAME, PATH, NAME, "Cancel", "s", str(job)],
                                capture_output=True, text=True)
    seen["answers"] += [bool(stranger.Cancel(job)), other_user.stdout.strip(), bool(hub.Cancel(job))]
    return False


bus.add_signal_receiver(cancellable, "Cancellable", NAME)
bus.add_signal_receiver(finished, "Finished", NAME)
job = hub.InstallDeb(package)
if when == "download":
    GLib.timeout_add(100, poll)
GLib.timeout_add_seconds(60, loop.quit)
loop.run()
print(seen)
wanted = {"can": [True], "answers": [False, "b false", True], "end": (False, "")} if when == "download" else {"can": [True, False], "answers": [False], "end": (True, "")}
sys.exit(seen != wanted)
