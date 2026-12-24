// leave-test.js <SessionService.qml>: what each way out does before it leaves
const src = require("fs").readFileSync(process.argv[2], "utf8");
const cut = (from, to) => {
    const i = src.indexOf(from), j = src.indexOf(to, i);
    if (i < 0 || j < 0) throw new Error("no " + from);
    return src.slice(i, j + to.length);
};
const ways = ["logout", "reboot", "softReboot", "rebootToFirmwareSetup", "poweroff"];
const step = cut("    function roninosLeave(", "\n    }\n");
const exited = cut("onExited: exitCode => {", "\n        }\n").replace("onExited: ", "").trim();
const guard = Object.fromEntries(ways.map(n => [n, new RegExp(`    function ${n}\\(\\) \\{\\n        if \\((!roninosLeave\\(.*\\))\\)\\n            return;\\n`).exec(src)]));
for (const n of ways) if (!guard[n]) throw new Error(n + " leaves without asking");
const fresh = locked => {
    const s = { roninosCleared: false, roninosNext: null, roninosQueued: null, Qt: { callLater: f => f() }, roninosStillOpen: "", left: 0, IdleService: { isShellLocked: locked },
        roninosLeaveProcess: { running: false, command: [] }, roninosLeaveOutput: { text: "" } };
    s.root = s;
    const body = ways.map(n => `function ${n}() { if (${guard[n][1]}) return; left++; }`).join("\n");
    const f = new Function("s", `with (s) { ${step}\n${body}\n return { roninosLeave, ${ways.join(", ")}, exited: ${exited} }; }`)(s);
    s.roninosLeave = f.roninosLeave;
    const end = code => { s.roninosLeaveProcess.running = false; f.exited(code); };
    return { s, f, end };
};
for (const n of ways) {
    const { s, f, end } = fresh(false);
    f[n]();
    const before = s.left, word = s.roninosLeaveProcess.command[4];
    end(0);
    console.log(`${n}: asks ${before ? "nobody" : word}, then ${s.left === 1 && !s.roninosCleared ? "once" : s.left}`);
}
let t = fresh(false);
t.f.reboot(); t.end(1);
console.log("stays: " + (t.s.left || "nothing"));
t = fresh(false);
t.f.reboot(); t.f.poweroff(); const stopped = !t.s.roninosLeaveProcess.running; t.end(1);
const second = t.s.roninosLeaveProcess.command[4], none = t.s.left; t.end(0);
console.log(`another way out: the first ${stopped && !none ? "stops" : "goes on"}, asks ${second}, then ${t.s.left === 1 ? "once" : t.s.left}`);
t = fresh(true);
t.f.poweroff(); const arg = t.s.roninosLeaveProcess.command[5];
t.s.roninosLeaveOutput.text = "Writer\n"; t.end(3);
const said = t.s.roninosStillOpen, still = t.s.left;
t.f.poweroff();
console.log(`locked: ${arg}, says ${said}, then ${still || "nothing"}; again: ${t.s.left === 1 ? "once" : t.s.left}`);
t = fresh(false);
t.f.reboot(); t.s.IdleService.isShellLocked = true; t.f.poweroff(); t.end(1);
console.log("locked while it waits: " + t.s.roninosLeaveProcess.command.slice(4).join(" "));
