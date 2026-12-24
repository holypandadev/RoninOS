// toast-fade-test.js <ToastService.qml>: what the notice has while it fades out, and the notice after it
const src = require("fs").readFileSync(process.argv[2], "utf8");
const fn = n => {
    const i = src.indexOf(`    function ${n}(`), j = src.indexOf("\n    }\n", i);
    if (i < 0 || j < 0) throw new Error("no function " + n);
    return src.slice(i, j + 6);
};
const names = ["isStickyCategory", "showToast", "hideToast", "processQueue"];
const make = new Function("s", `with (s) { ${names.map(fn).join("\n")}\n return { ${names.join(", ")} }; }`);
const s = { levelInfo: 0, levelWarn: 1, levelError: 2, currentMessage: "", currentLevel: 0, toastVisible: false, toastQueue: [],
    currentDetails: "", currentCommand: "", hasDetails: false, currentCategory: "", maxQueueSize: 3, lastErrorTime: {}, errorThrottleMs: 0,
    stickyCategories: [], resets: 0, resetToastState() { s.resets++; }, Timing: { holdShort: 1, holdMedium: 2, holdLong: 3, holdExtraLong: 4 },
    toastTimer: { interval: 0, on: false, start() { this.on = true; }, restart() { this.on = true; }, stop() { this.on = false; } } };
const t = make(s);
const now = () => [s.toastVisible, s.currentMessage, s.currentLevel, s.currentDetails, s.currentCommand, s.currentCategory, s.hasDetails].join("|");
t.showToast("Failed", 2, "why", "cmd", "cat");
const n = s.resets;
t.hideToast();
console.log("fading: " + now());
console.log("fading, folded: " + (s.resets !== n) + ", timer: " + s.toastTimer.on);
t.showToast("Next");
console.log("new: " + now() + ", folded: " + (s.resets > n) + ", timer: " + s.toastTimer.on);
t.showToast("Waiting", 1, "", "", "w");
t.hideToast();
console.log("queued: " + now());
t.hideToast();
t.showToast("Failed again", 2, "", "", "w");
console.log("same category after it left: " + now());
