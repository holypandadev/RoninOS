// Runs RoninOS's "Main screen" row (roninos-PrimaryScreenRow.qml: its functions, with DMS's settings
// stood in) for two screens: what it shows, what choosing a screen and "All screens" store, and the
// command it starts. Usage: node primary-screen-row-test.js <the row's .qml>
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8").split("\n");
const fn = name => {
    const i = src.findIndex(l => l.startsWith("    function " + name + "("));
    if (i < 0) throw new Error("no function " + name);
    const j = src.findIndex((l, k) => k > i && l === "    }");
    return src.slice(i, j + 1).join("\n").replace(/^    function /, "function ");
};
const prop = name => {
    const m = src.join("\n").match(new RegExp("readonly property \\w+ " + name + ": (.*)"));
    if (!m) throw new Error("no property " + name);
    return m[1];
};
const screens = [{ name: "DP-1", model: "A" }, { name: "HDMI-A-1", model: "B" }];
const run = [];
const SettingsData = {
    barConfigs: [{ id: "bar0", screenPreferences: ["all"] }, { id: "bar1", screenPreferences: ["all"] }],
    dockConfigs: [{ id: "dock0", screenPreferences: ["all"] }],
    screenPreferences: { wallpaper: ["all"] },
    getScreenDisplayName: s => s.name + " (" + s.model + ")",
    getScreenModelIndex: s => -1,
    getPrimaryBarConfig() { return this.barConfigs[0]; },
    isScreenInPreferences: (s, prefs) => prefs.some(p => p === "all" || p.name === s.name),
    updateBarConfig(id, v) { Object.assign(this.barConfigs.find(b => b.id === id), v); },
    updateDockConfig(id, v) { Object.assign(this.dockConfigs.find(d => d.id === id), v); },
    set(k, v) { this[k] = v; }
};
const Quickshell = { screens, execDetached: argv => run.push(argv) };
const I18n = { tr: s => s };
const row = new Function("SettingsData", "Quickshell", "I18n",
    "const allLabel = " + prop("allLabel") + ";\nconst components = " + prop("components") + ";\n" +
    ["label", "pref", "current", "apply"].map(fn).join("\n") + "\nreturn { current, apply };")(SettingsData, Quickshell, I18n);
const prefs = p => JSON.stringify(p);
console.log("shown at first: " + row.current());
row.apply("HDMI-A-1 (B)");
console.log("shown: " + row.current());
console.log("bars: " + SettingsData.barConfigs.map(b => prefs(b.screenPreferences)).join(" "));
console.log("dock: " + prefs(SettingsData.dockConfigs[0].screenPreferences));
console.log("lock screen: " + prefs(SettingsData.screenPreferences.lockScreen));
console.log("notifications: " + prefs(SettingsData.screenPreferences.notifications));
console.log("wallpaper: " + prefs(SettingsData.screenPreferences.wallpaper));
console.log("command: " + JSON.stringify(run[0]));
row.apply("All screens");
console.log("after All screens: " + row.current() + " " + SettingsData.barConfigs.map(b => prefs(b.screenPreferences)).join(" ") +
            " " + prefs(SettingsData.screenPreferences.lockScreen));
console.log("command: " + JSON.stringify(run[1]));
