// Loads DMS's LayoutResolver.js (a QML JavaScript library) and asks which screens a bar covers.
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8").replace(/^\.pragma library\s*$/m, "");
const R = new Function(src + "\nreturn { coversScreen };")();
const screens = [{ name: "DP-1", model: "A" }, { name: "HDMI-A-1", model: "B" }, { name: "DP-2", model: "C" }];
const on = prefs => screens.filter(s => R.coversScreen({ screenPreferences: prefs }, s, screens, "name")).map(s => s.name).join(" ");
console.log("main DP-1: " + on([{ name: "DP-1", model: "A" }]));
console.log("main unplugged: " + on([{ name: "DP-3", model: "D" }]));
console.log("all: " + on(["all"]));
