import QtQuick
import Quickshell
import qs.Common
import qs.Modules.Settings.Widgets

// RoninOS: one choice for the main screen (owner 18 Dec). It holds the bars, the dock, notifications,
// on-screen messages and the lock screen's password box; Hyprland (roninos/monitors.lua) puts the
// first desktops there, so apps open on it. "All screens" is DMS's own default.
SettingsDropdownRow {
    id: root

    readonly property string allLabel: I18n.tr("All screens")
    readonly property var components: ["notifications", "osd", "toast", "lockScreen", "notepad"]

    function label(screen) {
        return SettingsData.getScreenDisplayName(screen);
    }
    function pref(screen) {
        const p = {
            name: screen.name,
            model: screen.model || ""
        };
        const i = SettingsData.getScreenModelIndex(screen);
        if (i >= 0)
            p.modelIndex = i;
        return p;
    }
    function current() {
        const prefs = SettingsData.getPrimaryBarConfig()?.screenPreferences || ["all"];
        if (prefs.length !== 1 || prefs[0] === "all")
            return allLabel;
        const screen = Quickshell.screens.find(s => SettingsData.isScreenInPreferences(s, prefs));
        return screen ? label(screen) : allLabel;
    }
    function apply(value) {
        const screen = Quickshell.screens.find(s => label(s) === value) || null;
        const prefs = screen ? [pref(screen)] : ["all"];
        for (const bar of (SettingsData.barConfigs || []))
            SettingsData.updateBarConfig(bar.id, {
                screenPreferences: prefs
            });
        for (const dock of (SettingsData.dockConfigs || []))
            SettingsData.updateDockConfig(dock.id, {
                screenPreferences: prefs
            });
        const all = Object.assign({}, SettingsData.screenPreferences || {});
        for (const id of components)
            all[id] = prefs;
        SettingsData.set("screenPreferences", all);
        Quickshell.execDetached(["sh", "-c", 'f="$HOME/.config/roninos/primary-screen"; mkdir -p "${f%/*}"; if [ -n "$1" ]; then printf "%s\\n" "$1" > "$f"; else rm -f "$f"; fi; [ ! -w /var/lib/roninos/login-screen ] || printf "%s\\n" "$1" > /var/lib/roninos/login-screen; hyprctl reload >/dev/null 2>&1', "sh", screen ? screen.name : ""]);
    }

    width: parent?.width ?? 0
    visible: Quickshell.screens.length > 1
    text: I18n.tr("Main screen")
    description: I18n.tr("The bar, the dock, notifications and the lock screen show here, and apps open here")
    options: [allLabel].concat(Quickshell.screens.map(s => label(s)))
    currentValue: current()
    onValueChanged: value => apply(value)
}
