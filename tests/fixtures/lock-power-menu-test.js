// lock-power-menu-test.js <dms>: on which screen the power button opens the menu with the session locked. The lock screen is
// drawn on the screens chosen for it (Settings > Displays, Main screen); on the others it is there and not seen.
const fs = require("fs"), q = process.argv[2];
const content = fs.readFileSync(q + "/Modules/Lock/LockScreenContent.qml", "utf8"), lock = fs.readFileSync(q + "/Modules/Lock/Lock.qml", "utf8");
const block = (src, from, end) => {
    const i = src.indexOf(from), j = src.indexOf(end, i);
    if (i < 0 || j < 0) throw new Error("no " + from);
    return src.slice(src.indexOf("{", i) + 1, j);
};
const pressed = block(content, "function onRoninosLockPowerMenu() {", "\n        }\n");
const drawn = block(lock, "property bool isActiveScreen: {", "\n            }\n");
const run = (names, chosen, focused) => {
    const screens = names.map(name => ({ name })), menus = [];
    const SettingsData = { getFilteredScreens: () => screens.filter(s => chosen.includes(s.name)) }, Quickshell = { screens };
    const CompositorService = { getFocusedScreenName: () => focused };
    for (const screen of screens) {
        const seen = new Function("s", `with (s) { ${drawn} }`)({ screen, SettingsData, Quickshell });
        const root = { screenName: screen.name, showPowerMenu: () => menus.push(screen.name + (seen ? "" : " (not seen)")) };
        new Function("s", `with (s) { ${pressed} }`)({ root, SettingsData, Quickshell, CompositorService });
    }
    return menus.join(", ") || "no menu";
};
console.log("one screen: " + run(["eDP-1"], ["eDP-1"], "eDP-1"));
console.log("on both, the second in use: " + run(["DP-1", "HDMI-A-1"], ["DP-1", "HDMI-A-1"], "HDMI-A-1"));
console.log("on the main one, in use: " + run(["DP-1", "HDMI-A-1"], ["DP-1"], "DP-1"));
console.log("on the main one, the other in use: " + run(["DP-1", "HDMI-A-1"], ["DP-1"], "HDMI-A-1"));
