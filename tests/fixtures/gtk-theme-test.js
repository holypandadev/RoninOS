// The shell's own patchGtk3colors and refreshGtkTheme (Theme.qml) with its real gtk.sh, in a new
// account's home: which GTK theme is left after a switch to light and to dark.
//   node gtk-theme-test.js <dms qml folder> <new account's home> <folder with the system's themes>
const fs = require("fs"), os = require("os"), path = require("path"), { spawnSync } = require("child_process");
const [, , qml, skel, data] = process.argv;
const text = fs.readFileSync(path.join(qml, "Common/Theme.qml"), "utf8");
const fn = name => {
  const i = text.indexOf(`    function ${name}(`), end = text.indexOf("\n    }\n", i);
  if (i < 0 || end < 0) throw new Error(`no ${name} in Theme.qml`);
  return text.slice(i, end + 7);
};
const home = fs.mkdtempSync(path.join(os.tmpdir(), "gtk-")), bin = path.join(home, "bin");
fs.cpSync(path.join(skel, ".config"), path.join(home, ".config"), { recursive: true });
fs.mkdirSync(bin);
// gsettings, kept in a file; what is set is noted
fs.writeFileSync(path.join(bin, "gsettings"), '#!/bin/sh\ncase $1 in get) cat "$HOME/theme" ;; set) echo "$4" > "$HOME/theme"; echo "$4" >> "$HOME/set" ;; esac\n', { mode: 0o755 });
const env = { PATH: `${bin}:${process.env.PATH}`, HOME: home, XDG_DATA_DIRS: data };
const SessionData = { isLightMode: false }, log = { warn: m => console.log("warning:", m) };
const GSettings = { getCmd: (s, k) => `gsettings get ${s} ${k}`, setCmd: (s, k, v) => `gsettings set ${s} ${k} '${v}'` };
const Proc = { runCommand: (id, cmd, done) => { const r = spawnSync(cmd[0], cmd.slice(1), { env, encoding: "utf8" }); done(r.stdout, r.status); } };
const patchGtk3colors = new Function("SessionData", "GSettings", "Proc", "log", "shellDir", "configDir",
  `${fn("refreshGtkTheme")}\n${fn("patchGtk3colors")}\nreturn patchGtk3colors;`)(SessionData, GSettings, Proc, log, qml, path.join(home, ".config"));
const go = (name, was, light) => {
  fs.writeFileSync(path.join(home, "theme"), was + "\n"); fs.writeFileSync(path.join(home, "set"), "");
  SessionData.isLightMode = light; patchGtk3colors(false);
  const set = fs.readFileSync(path.join(home, "set"), "utf8").trim().split("\n").join(" ");
  console.log(`${name}: ${fs.readFileSync(path.join(home, "theme"), "utf8").trim()}; set: ${set || "-"}`);
};
go("to light", "adw-gtk3-dark", true);
go("to dark", "adw-gtk3", false);
const theme = n => path.join(home, ".local/share/themes", n, "gtk-3.0");
const color = (n, f) => (fs.readFileSync(path.join(theme(n), f), "utf8").match(/window_bg_color (\S+);/g) || []).join(" ");
const colors = c => fs.writeFileSync(path.join(home, ".config/gtk-3.0/dank-colors.css"), `/* BEGIN DMS OVERRIDE */\n@define-color window_bg_color ${c};\n/* END DMS OVERRIDE */\n`);
colors("#eeeeee"); go("light colours", "adw-gtk3-dark", true);
go("light already", "adw-gtk3", true);
console.log("in the light theme:", color("adw-gtk3", "gtk.css"));
colors("#111111"); go("dark colours", "adw-gtk3", false);
console.log("in the dark theme:", color("adw-gtk3-dark", "gtk.css"), "and the light one keeps:", color("adw-gtk3", "gtk.css"));
fs.appendFileSync(path.join(data, "themes/adw-gtk3-dark/gtk-3.0/gtk.css"), "/* new version */\n");
go("after an update of the theme", "adw-gtk3-dark", false);
const dark = fs.readFileSync(path.join(theme("adw-gtk3-dark"), "gtk.css"), "utf8");
console.log("the copy has the new version:", dark.includes("new version"), color("adw-gtk3-dark", "gtk.css"));
const css = v => path.join(home, ".config", v, "gtk.css"), was = f => fs.readFileSync(path.join(skel, ".config", f, "gtk.css"), "utf8");
console.log("gtk.css as shipped:", fs.readFileSync(css("gtk-3.0"), "utf8") === was("gtk-3.0"), fs.readFileSync(css("gtk-4.0"), "utf8") === was("gtk-4.0"));
go("another theme, to light", "Adwaita", true);
go("another theme, to dark", "Breeze", false);
// somebody's own gtk.css, without the shell's colours: no copies, and light and dark still change
fs.rmSync(path.join(home, ".local/share/themes"), { recursive: true, force: true });
fs.writeFileSync(css("gtk-3.0"), "* { color: red; }\n");
go("own gtk.css, to light", "adw-gtk3-dark", true);
console.log("own gtk.css: copies", fs.existsSync(path.join(home, ".local/share/themes")) ? "yes" : "none", "- kept", fs.readFileSync(css("gtk-3.0"), "utf8").trim());
fs.rmSync(home, { recursive: true });
