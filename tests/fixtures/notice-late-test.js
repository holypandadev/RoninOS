// notice-late-test.js <NotificationPopupManager.qml>: which notices are still there after ten turns of what clears the lost ones
const src = require("fs").readFileSync(process.argv[2], "utf8");
const at = src.indexOf("onTriggered: {", src.indexOf("id: sweeper"));
if (at < 0) throw new Error("no sweeper");
const body = src.slice(src.indexOf("{", at), src.indexOf("\n        }\n", at) + 10);
const NotificationUrgency = { Low: 0, Normal: 1, Critical: 2 }, Component = { Null: 0, Ready: 1 };
const run = o => {
    const p = { status: 1, visible: true, exiting: false, hasValidData: true, _isDestroying: false, _entryStarted: false,
        surfaceReady: false, unmappedSweeps: 0, notificationData: { urgency: NotificationUrgency.Normal }, forceExit() {}, ...o };
    const manager = { popupWindows: [p], _forgetQueued() {}, _repositionAll() {} }, sweeper = { on: true, stop() { this.on = false; } };
    let turns = 0;
    while (sweeper.on && turns < 10) {
        new Function("manager", "sweeper", "Component", "NotificationUrgency", body)(manager, sweeper, Component, NotificationUrgency);
        turns++;
    }
    return manager.popupWindows.length ? "stays" : `gone at turn ${turns}`;
};
const urgent = { urgency: NotificationUrgency.Critical };
console.log("urgent, not drawn yet: " + run({ notificationData: urgent }));
console.log("another, not drawn: " + run({}));
console.log("drawn: " + run({ surfaceReady: true, _entryStarted: true }));
console.log("urgent, answered before it was drawn: " + run({ notificationData: null, hasValidData: false }));
console.log("urgent, closed: " + run({ notificationData: urgent, visible: false }));
