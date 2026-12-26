// polkit-locked-test.js <PolkitService.qml>: the requests waiting as the session locks, those that come while it is locked, and the next one
const src = require("fs").readFileSync(process.argv[2], "utf8");
const body = (from, end) => {
    const i = src.indexOf(from), j = src.indexOf(end, i);
    if (i < 0 || j < 0) throw new Error("not found: " + from);
    return src.slice(src.indexOf("{", i) + 1, j);
};
const binding = n => src.match(new RegExp(`readonly property bool ${n}: (.*)`))[1];
const s = { IdleService: { isShellLocked: false }, SessionService: { locked: false, sessionId: "" }, _lockStateWaitOver: false,
    authFailed: false, log: { info() {} }, shown: [], selectCurrentUserIdentity() {}, agent: { flow: null } };
s.root = s;
s.requestStarted = () => s.shown.push(s.agent.flow.name);
const evaluate = n => new Function("s", `with (s) { return ${binding(n)}; }`)(s);
Object.defineProperty(s, "lockStateKnown", { get: () => evaluate("lockStateKnown") });
Object.defineProperty(s, "sessionLocked", { get: () => evaluate("sessionLocked") });
s.rejectWhileLocked = new Function("s", `with (s) { ${body("function rejectWhileLocked()", "\n    }\n")} }`).bind(null, s);
const started = new Function("s", `with (s) { ${body("function onAuthenticationRequestStarted()", "\n        }\n")} }`).bind(null, s);
const changed = new Function("s", `with (s) { ${src.match(/\n    onSessionLockedChanged: (.*)/)[1]} }`).bind(null, s);
// the agent as RoninOS's runtime has it (its own test is in packages/dux-qt-runtime): one request at a time, and the
// next one starts from the event loop once the last one is over
const queue = [], refused = [], loop = [];
const settle = () => { while (loop.length) loop.shift()(); };
const next = () => { if (s.agent.flow || !queue.length) return; s.agent.flow = queue.shift(); started(); };
const request = name => {
    const flow = { name, isCompleted: false, isCancelled: false, cancelAuthenticationRequest() {
        if (this.isCancelled) throw new Error("refused twice: " + name);
        this.isCancelled = this.isCompleted = true; refused.push(name); s.agent.flow = null; loop.push(next);
    } };
    queue.push(flow);
    next(); settle();
};
const say = t => { console.log(`${t}: shown ${s.shown.join(" ") || "-"}; refused ${refused.join(" ") || "-"}; waiting ${s.agent.flow?.name ?? "-"}`); s.shown.length = refused.length = 0; };
request("early"); say("state unknown");
s.SessionService.sessionId = "3"; changed();
request("a"); request("b"); request("c"); say("unlocked");
s.IdleService.isShellLocked = true; changed(); settle(); say("locked");
request("d"); say("while locked");
s.SessionService.locked = true; s.IdleService.isShellLocked = false; changed(); request("e"); say("only the session says so");
s.SessionService.locked = false; changed(); request("f"); say("unlocked again");
