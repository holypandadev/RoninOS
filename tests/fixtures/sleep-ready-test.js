// sleep-ready-test.js <Lock.qml>: when the shell says that the lock screen is up as the PC goes to sleep
const src = require("fs").readFileSync(process.argv[2], "utf8");
const when = /readonly property bool roninosAsleepCovered: (.*)/.exec(src);
if (!when) throw new Error("no roninosAsleepCovered");
const i = src.indexOf("onRoninosAsleepCoveredChanged: {");
const then = src.slice(i, src.indexOf("\n    }\n", i) + 6).replace("onRoninosAsleepCoveredChanged: ", "");
const run = o => {
    const said = [];
    const s = { shouldLock: true, releasing: false, sessionLock: { secure: true }, log: { info() {}, warn() {} },
        SessionService: { loginctlAvailable: true, preparingForSleep: true }, DMSService: { apiVersion: 2, sendRequest: m => said.push(m) }, ...o };
    s.roninosAsleepCovered = new Function("s", `with (s) { return ${when[1]}; }`)(s);
    new Function("s", `with (s) { (() => ${then})(); }`)(s);
    return said.join(" ") || "nothing";
};
console.log("covered: " + run({}));
console.log("waking up: " + run({ SessionService: { loginctlAvailable: true, preparingForSleep: false } }));
console.log("not covered yet: " + run({ sessionLock: { secure: false } }));
console.log("being opened: " + run({ releasing: true }));
console.log("open: " + run({ shouldLock: false }));
