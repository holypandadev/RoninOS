// Evaluates, from DMS's PillTooltip.qml as RoninOS packages it, when a bar item's label is held back.
// Usage: node bar-label-test.js <PillTooltip.qml>
const qml = require("fs").readFileSync(process.argv[2], "utf8");
const blocked = qml.match(/readonly property bool effectiveBlocked: (.*)/)[1];
const panel = qml.match(/readonly property var openPanel: \{\n([\s\S]*?)\n    \}/);
const here = { name: "DP-1" }, there = { name: "HDMI-1" };
const held = (own, open, hover = false) => {
    const pill = { parentScreen: here, popoutTarget: { shouldBeVisible: own } };
    const PopoutManager = { getActivePopout: screen => screen && open[screen.name] || null };
    const openPanel = panel ? new Function("pill", "PopoutManager", "panelChanges", panel[1])(pill, PopoutManager, 0) : null;
    return new Function("blocked", "pill", "openPanel", "return " + blocked)(hover, pill, openPanel) ? "held" : "shown";
};
const open = { shouldBeVisible: true }, closing = { shouldBeVisible: false };
console.log("no panel: " + held(false, {}));
console.log("its own panel: " + held(true, { "DP-1": open }));
console.log("another panel: " + held(false, { "DP-1": open }));
console.log("a panel closing: " + held(false, { "DP-1": closing }));
console.log("a panel on another screen: " + held(false, { "HDMI-1": open }));
console.log("panels that open by hovering: " + held(false, {}, true));
