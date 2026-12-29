// lock-died-test.js <Lock.qml>: what logind is told as the lock screen is asked for and given up, before it is drawn
const src = require("fs").readFileSync(process.argv[2], "utf8");
const body = name => {
    const i = src.indexOf(name);
    if (i < 0) throw new Error("no " + name);
    return src.slice(src.indexOf("{", i), src.indexOf("\n    }\n", i) + 6);
};
const run = o => {
    const said = [];
    const s = { shouldLock: true, capturing: false, releasing: false, sharedPasswordBuffer: "", inputRevealed: false,
        IdleService: {}, SettingsData: { loginctlLockIntegration: true }, releaseDeadline: { stop() {} },
        dropEntrance() {}, dropCurtains() {}, abandonCapture() {},
        DMSService: { isConnected: true, setLockedHint: locked => said.push(locked ? "locked" : "open") }, ...o };
    s.notifyLockedHint = locked => new Function("s", "locked", `with (s) { (() => ${body("function notifyLockedHint")})(); }`)(s, locked);
    new Function("s", `with (s) { (() => ${body("onShouldLockChanged:")})(); }`)(s);
    return said.join(" ") || "nothing";
};
console.log("asked for: " + run({}));
console.log("given up: " + run({ shouldLock: false }));
console.log("logind is left out: " + run({ SettingsData: { loginctlLockIntegration: false } }));
