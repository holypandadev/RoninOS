// Runs DMS's DockPins.js and DockConfig.js (as RoninOS packages them) for a dock with pins whose
// apps are gone. Usage: node dock-pins-test.js <dms Common/settings dir>
const fs = require("fs");
const dir = process.argv[2];
const lib = (file, names, folders) => new Function("AppFolders", fs.readFileSync(dir + "/" + file, "utf8").replace(/^\.(pragma|import).*$/gm, "") +
    "\nreturn {" + names.join(",") + "};")(folders);
const Folders = lib("AppFolders.js", ["folderForApp", "removeApp", "addApp", "createFolder", "folderById"]);
const Pins = lib("DockPins.js", ["shown", "withHidden"], Folders);
const pins = ["a", "gone1", "b", { id: "f1", name: "F", apps: ["gone1", "c"] }, { id: "f2", name: "G", apps: ["gone2"] }, "gone2", "d"];
const text = list => list.map(p => p.id ?? p).join(" ");
const shown = Pins.shown(pins, id => !id.startsWith("gone"));
console.log("shown: " + text(shown));
console.log("all there: " + (text(Pins.shown(pins, () => true)) === text(pins)));
// the dock moves what it shows; what it does not show keeps its place in the settings
console.log("unchanged: " + text(Pins.withHidden(pins, shown, shown)));
console.log("d first: " + text(Pins.withHidden(pins, shown, ["d", "a", "b", pins[3]])));
console.log("one more: " + text(Pins.withHidden(pins, shown, shown.concat("new"))));
