// sleep-lock-test.js <SessionService.qml>: when the shell itself asks for the lock as the PC goes to sleep
const src = require("fs").readFileSync(process.argv[2], "utf8");
const cut = (from, to) => {
    const i = src.indexOf(from), j = src.indexOf(to, i);
    if (i < 0 || j < 0) throw new Error("no " + from);
    return src.slice(i, j + to.length);
};
const ask = cut("    function roninosLockAsleep(", "\n    }\n");
const changed = cut("onPreparingForSleepChanged: {", "\n    }\n").replace("onPreparingForSleepChanged: ", "").trim();
const setting = cut("function onLockBeforeSuspendChanged() {", "\n        }\n");
const run = (preparing, locked, wanted, way) => {
    const asked = [];
    const s = { preparingForSleep: preparing, locked, sleepRequested: true, sleepRequestTimeout: { stop() {} }, log: { warn() {} },
        SettingsData: { lockBeforeSuspend: wanted, loginctlLockIntegration: true }, syncLockBeforeSuspend() {}, syncSleepInhibitor() {},
        DMSService: { sendRequest: m => asked.push(m) } };
    s.root = s;
    const f = new Function("s", `with (s) { ${ask}\n ${setting}\n return { changed: () => ${changed}, setting: onLockBeforeSuspendChanged }; }`)(s);
    f[way]();
    return asked.join(" ") || "nothing";
};
console.log("going to sleep: " + run(true, false, true, "changed"));
console.log("already locked: " + run(true, true, true, "changed"));
console.log("not to be locked: " + run(true, false, false, "changed"));
console.log("waking up: " + run(false, false, true, "changed"));
console.log("the setting comes while it goes to sleep: " + run(true, false, true, "setting"));
console.log("the setting turned on in use: " + run(false, false, true, "setting"));
