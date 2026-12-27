// The shell's own setLightMode (SessionData.qml) and parseAndLoadColors (Theme.qml): what happens, in
// order, when the light or dark mode changes, chosen by hand or by the wallpaper's colours.
//   node mode-saved-test.js <dms qml folder>
const fs = require("fs"), path = require("path"), qml = process.argv[2];
const fn = (file, name) => {
  const lines = fs.readFileSync(path.join(qml, file), "utf8").split("\n");
  const i = lines.findIndex(l => l.trimStart().startsWith(`function ${name}(`));
  if (i < 0) throw new Error(`no ${name} in ${file}`);
  const end = lines[i].match(/^ */)[0] + "}";
  return lines.slice(i, lines.indexOf(end, i) + 1).join("\n");
};
const run = (label, { hyprland = true, was = false, smart = true, mode }) => {
  const did = [];
  const Quickshell = { env: v => (v === "HYPRLAND_INSTANCE_SIGNATURE" && hyprland ? "x" : null) };
  const Proc = { runCommand: (id, cmd) => did.push(cmd.join(" ")) };
  const session = { isLightMode: was, isSwitchingMode: false };
  const later = [];
  const setLightMode = new Function("s", "did", "Quickshell", "Proc", "Qt",
    `with (s) { ${fn("Common/SessionData.qml", "setLightMode")}; return setLightMode; }`)(
    Object.assign(session, { perModeWallpaper: false, perMonitorWallpaper: false, wallpaperPath: "/a", roninosKatanaFor: p => p,
      syncWallpaperForCurrentMode: () => {}, saveSettings: () => did.push("saved " + (session.isLightMode ? "light" : "dark")) }),
    did, Quickshell, Proc, { callLater: f => later.push(f) });
  session.setLightMode = setLightMode;
  if (mode === undefined) setLightMode(!was, true);
  else new Function("dynamicColorsFileView", "root", "SettingsData", "SessionData", "currentTheme", "dynamic", "ToastService", "log",
    `${fn("Common/Theme.qml", "parseAndLoadColors")}\nparseAndLoadColors();`)(
    { text: () => JSON.stringify({ mode }) }, {}, { matugenSmartMode: smart, updateCosmicThemeMode: () => {} }, session,
    "dynamic", "dynamic", { clearWallpaperError: () => {} }, { error: (m, e) => did.push("error " + e) });
  console.log(`${label}: ${did.join(", ") || "-"}`);
};
run("by hand", {});
run("by hand, not in Hyprland", { hyprland: false });
run("a light wallpaper", { mode: "light" });
run("a dark wallpaper", { mode: "dark", was: true });
run("a wallpaper of the same mode", { mode: "dark" });
run("a wallpaper, the mode by hand", { mode: "light", smart: false });
