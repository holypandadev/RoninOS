// Runs DMS's own screen choices (LayoutResolver.js, DockConfig.js and two functions taken out of
// ShellLayout.qml and SettingsData.qml) for three screens, one of them the unplugged main one.
// Usage: node covers-screen-test.js <dms Common dir>
const fs = require("fs");
const dir = process.argv[2];
const lib = (file, names) => new Function(fs.readFileSync(dir + "/" + file, "utf8").replace(/^\.pragma library\s*$/m, "") +
    "\nreturn {" + names.join(",") + "};")();
// a QML function, from its "    function name(" line to its closing "    }"
const fn = (file, name) => {
    const lines = fs.readFileSync(dir + "/" + file, "utf8").split("\n");
    const i = lines.findIndex(l => l.startsWith("    function " + name + "("));
    if (i < 0) return "";
    const j = lines.findIndex((l, k) => k > i && l === "    }");
    return lines.slice(i, j + 1).join("\n");
};
const Resolver = lib("LayoutResolver.js", ["coversScreen", "screenMatches"]);
const Dock = lib("settings/DockConfig.js", ["pick"]);
const screens = [{ name: "DP-1", model: "A" }, { name: "HDMI-A-1", model: "B" }, { name: "DP-2", model: "C" }];
const names = list => list.map(s => s.name).join(" ") || "none";
const main = { name: "DP-3", model: "D" };   // unplugged

// bars: ShellLayout.coversScreen (and what RoninOS adds beside it)
const SettingsData = { displayNameMode: "name", getPrimaryBarConfig: () => ({ id: "bar0" }) };
const layout = new Function("Resolver", "SettingsData", "screens",
    fn("ShellLayout.qml", "coversScreen") + "\n" + fn("ShellLayout.qml", "roninosMainGone") + "\nreturn coversScreen;")(Resolver, SettingsData, screens);
const bar = (id, prefs) => names(screens.filter(s => layout({ id, screenPreferences: prefs }, s)));
console.log("main bar on DP-1: " + bar("bar0", [{ name: "DP-1" }]));
console.log("main bar, main unplugged: " + bar("bar0", [main]));
console.log("other bar, its screen unplugged: " + bar("bar1", [main]));
console.log("main bar turned off: " + bar("bar0", []));

// docks: one per edge of a screen
const dock = prefs => names(screens.filter(s => Dock.pick([{ screenPreferences: prefs, enabled: true }], s, screens)));
console.log("dock on DP-1: " + dock([{ name: "DP-1" }]));
console.log("dock, main unplugged: " + dock([main]));
console.log("dock turned off: " + dock([]));

// notifications, messages and the lock screen: SettingsData.getFilteredScreens
const shell = { realScreens: screens };
const filtered = (prefs, id) => names(new Function("screenPreferences", "ShellLayout", "isScreenInPreferences", "showOnLastDisplay",
    fn("SettingsData.qml", "getFilteredScreens") + "\nreturn getFilteredScreens;")(
    { [id]: prefs }, shell, (s, p) => Resolver.screenMatches(s, p, screens, "name"), {})(id));
console.log("lock, main unplugged: " + filtered([main], "lockScreen"));
console.log("notifications, main unplugged: " + filtered([main], "notifications"));
console.log("notifications on DP-1: " + filtered([{ name: "DP-1" }], "notifications"));
console.log("wallpaper, its screen unplugged: " + filtered([main], "wallpaper"));
