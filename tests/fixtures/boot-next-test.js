// boot-next-test.js <dms/Services>: "Reboot to Windows" with an app that has something unsaved
const fs = require("fs"), vm = require("vm"), dir = process.argv[2];
const boot = fs.readFileSync(dir + "/BootEntryService.qml", "utf8"), session = fs.readFileSync(dir + "/SessionService.qml", "utf8");
const BootEntries = vm.createContext({});
vm.runInContext(fs.readFileSync(dir + "/BootEntries.js", "utf8").replace(/^\.pragma.*$/m, ""), BootEntries);
const cut = (src, from, to) => {
    const i = src.indexOf(from), j = src.indexOf(to, i);
    if (i < 0 || j < 0) throw new Error("no " + from);
    return src.slice(i, j + to.length);
};
// every function of a service's own level, and what its processes do when they end
const functions = src => src.match(/^    function \w+\([^)]*\)[^{\n]*\{\n[\s\S]*?^    \}\n/gm).map(f => f.replace(/\)[^{\n]*\{/, ") {"));
const exited = (src, id) => cut(src.slice(src.indexOf(`id: ${id}\n`)), "onExited: exitCode => {", "\n        }\n").replace("onExited: ", "").trim();
const run = (s, body) => new Function("s", `with (s) { ${body} }`)(s);

const listing = "BootCurrent: 0001\nBoot0001* RoninOS\tHD(1)\nBoot0003* Windows Boot Manager\tHD(2)\n";
const fresh = () => {
    const did = [];
    const quiet = { log: { info() {}, warn() {} }, ToastService: { showError: (...a) => did.push("error " + a.join(" ")) }, I18n: { tr: t => t }, Qt: { callLater: f => f() } };
    const S = { ...quiet, roninosCleared: false, roninosNext: null, roninosQueued: null, roninosStillOpen: "", IdleService: { isShellLocked: false }, SettingsData: { customPowerActionReboot: "" },
        roninosLeaveProcess: { running: false, command: [] }, roninosLeaveOutput: { text: "" }, Quickshell: { execDetached: c => did.push(c.join(" ")) }, powerManagerCommand: a => ["systemctl", a] };
    S.root = S;
    Object.assign(S, run(S, `${functions(session).filter(f => /function (roninosLeave|reboot)\(/.test(f)).join("\n")} return { roninosLeave, reboot };`));
    const left = run(S, `return ${exited(session, "roninosLeaveProcess")}`);
    const B = { ...quiet, SessionService: S, BootEntries, status: "unknown", errorText: "", entries: [], currentId: "", unavailableReason: "", _pendingEntry: null,
        listProcess: { running: false, exitNoEfi: 3, exitNoTool: 4 }, listOutput: { text: listing }, listErrors: { text: "" }, setErrors: { text: "" }, setProcess: { running: false, command: [] } };
    B.root = B;
    const mine = functions(boot), names = mine.map(f => /function (\w+)/.exec(f)[1]);
    Object.assign(B, run(B, `${mine.join("\n")} return { ${names.join(", ")} };`));
    const listed = run(B, `return ${exited(boot, "listProcess")}`), set = run(B, `return ${exited(boot, "setProcess")}`);
    // what is running ends, one after another; leave: what each question to the open apps comes to
    const end = (...leave) => {
        for (let i = 0; i < 20; i++) {
            if (B.listProcess.running) { B.listProcess.running = false; listed(0); }
            else if (B.setProcess.running) { B.setProcess.running = false; did.push(B.setProcess.command.slice(1).join(" ")); set(0); }
            else if (S.roninosLeaveProcess.running) { S.roninosLeaveProcess.running = false; const code = leave.shift() ?? 0; did.push(code ? "stays" : "apps closed"); left(code); }
            else break;
        }
        return did.join(", ");
    };
    return { B, end };
};
const windows = { id: "0003", label: "Windows Boot Manager" };
let t = fresh();
t.B.rebootTo(windows);
console.log("Stay: " + t.end(1));
t = fresh();
t.B.rebootTo(windows);
console.log("nothing unsaved: " + t.end(0, 0));
t = fresh();
t.B.rebootTo({ id: "0003", label: "Ubuntu" });
console.log("an entry that changed: " + t.end(0, 0));
