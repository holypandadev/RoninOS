// Plasma's panel starts with the apps of RoninOS's Dock, in its order, and KDE's own settings. Plasma runs each file of
// this folder once for each person: a list somebody changed is left alone, also one left empty (it reads as "").
// org.gnome.Nautilus is RoninOS's file manager.
const plasmas = "applications:systemsettings.desktop,applications:org.kde.discover.desktop,preferred://filemanager,preferred://browser";
const apps = ["firefox", "org.roninos.Hub", "org.gnome.Terminal", "org.gnome.Nautilus", "systemsettings"];
for (const panel of panels()) {
    for (const widget of panel.widgets()) {
        if (!["org.kde.plasma.icontasks", "org.kde.plasma.taskmanager"].includes(widget.type))
            continue;
        widget.currentConfigGroup = ["General"];
        if (["not chosen", plasmas].includes(String(widget.readConfig("launchers", "not chosen"))))
            widget.writeConfig("launchers", apps.map(app => "applications:" + app + ".desktop"));
    }
}
