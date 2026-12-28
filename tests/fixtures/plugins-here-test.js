// The plugin browser's own functions (PluginBrowser.qml, PluginRanking.js) over a registry: what it lists, what a link
// to install one says and what a plugin's page names as similar.
//   node plugins-here-test.js <dms qml folder> [registry.json]
const fs = require("fs"), path = require("path"), qml = process.argv[2];
const file = p => fs.readFileSync(path.join(qml, p), "utf8");
const browser = file("Modules/Settings/PluginBrowser.qml").split("\n");
const fn = name => {
  const i = browser.findIndex(l => l.trimStart().startsWith(`function ${name}(`));
  if (i < 0) throw new Error(`no ${name}`);
  const end = browser[i].match(/^ */)[0] + "}";
  return browser.slice(i, browser.indexOf(end, i) + 1).join("\n");
};
const js = file("Common/PluginRanking.js").replace(/^\.pragma.*$/m, "");
const PluginRanking = new Function(js + "\nreturn {" + [...js.matchAll(/^function (\w+)/gm)].map(m => m[1]).join() + "};")();
const p = (id, compositors, more = {}) => ({ id, name: id.toUpperCase(), compositors, ...more });
const small = [p("any", ["any"], { similar: ["niri", "both", "gone"] }), p("none", undefined), p("both", ["niri", "hyprland"]),
  p("hypr", ["hyprland"]), p("niri", ["niri"]), p("two", ["niri", "sway"]), p("had", ["niri"], { installed: true })];
String.prototype.arg = function (v) { return this.replace(/%\d/, v); };
const open = (registry, compositor, link = "") => {
  const said = [];
  const root = { allPlugins: [], otherDesktopPlugins: [], isLoading: false, loadError: "", visible: true, pendingInstallHandled: false,
    updateFilteredPlugins() {}, detailKeyFor: x => x.id, hide() {}, thirdPartyWarning: () => "", PluginRanking,
    CompositorService: { isNiri: compositor === "niri", isHyprland: compositor === "hyprland" },
    PopoutService: { pendingPluginInstall: link }, I18n: { tr: s => s }, HtmlSanitize: { isSafeLink: () => true },
    ToastService: { showError: s => said.push(s) }, installConfirm: { showWithOptions: o => said.push("asks: " + o.message.split("\n")[0]) },
    DMSService: { apiVersion: 1, listPlugins: done => done({ result: registry }) } };
  root.root = root;
  const f = new Function("s", `with (s) { ${["rankingCompositor", "refreshPlugins", "checkPendingInstall", "relatedPlugins"].map(fn).join("\n")}
    s.checkPendingInstall = checkPendingInstall; s.rankingCompositor = rankingCompositor; return { refreshPlugins, relatedPlugins }; }`)(root);
  f.refreshPlugins();
  return { ids: root.allPlugins.map(x => x.id), said, related: id => f.relatedPlugins(root.allPlugins.find(x => x.id === id)).map(x => x.name) };
};
if (process.argv[3]) {
  const all = JSON.parse(fs.readFileSync(process.argv[3])).plugins, is = open(all, "hyprland").ids;
  console.log(`${all.length} in the registry, ${is.length} offered, only for others and offered: ${all.filter(x => is.includes(x.id) && PluginRanking.unsupportedOn(x, "hyprland").length).length}`);
} else {
  console.log("in Hyprland:", open(small, "hyprland").ids.join(" "));
  console.log("in niri:", open(small, "niri").ids.join(" "));
  console.log("similar:", open(small, "hyprland").related("any").join(" "));
  for (const id of ["niri", "both", "nothing"]) console.log(`link to ${id}:`, open(small, "hyprland", id).said.join(" | "));
}
