// Runs the bar's updates icon logic (roninos-updates-state.js, a QML JavaScript library) under node
// and prints one line per case. Usage: node updates-state-test.js <roninos-updates-state.js>
const fs = require("fs");
const vm = require("vm");
const src = fs.readFileSync(process.argv[2], "utf8").replace(/^\.pragma library\s*$/m, "");
const lib = {};
vm.runInNewContext(src, lib);
const now = 1_800_000_000;
const day = 24 * 60 * 60;
const cases = {
  "fresh-none": JSON.stringify({ checked: now - 60, count: 0, failed: false, restart: false }),
  "fresh-two": JSON.stringify({ checked: now - 60, count: 2, failed: false, restart: false }),
  "failed": JSON.stringify({ checked: now - 60, count: 0, failed: true, restart: false }),
  "old": JSON.stringify({ checked: now - 2 * day, count: 0, failed: false, restart: false }),
  "never": JSON.stringify({ checked: 0, count: 0, failed: false, restart: false }),
  "missing": "",
  "restart": JSON.stringify({ checked: now - 60, count: 0, failed: false, restart: true }),
  // a check that failed for want of internet (RoninHub says "offline"), after a good one an hour
  // ago, and after none for two days
  "offline": JSON.stringify({ checked: now - 60 * 60, count: 0, failed: true, offline: true, restart: false }),
  "offline-two": JSON.stringify({ checked: now - 60 * 60, count: 2, failed: true, offline: true, restart: false }),
  "offline-old": JSON.stringify({ checked: now - 2 * day, count: 0, failed: true, offline: true, restart: false }),
  // ...and after none for four days (a laptop that sleeps every night: never a day awake)
  "offline-week": JSON.stringify({ checked: now - 4 * day, count: 0, failed: true, offline: true, restart: false }),
  // ...and with no good check ever, or one dated in the future (a clock not yet set): unknown
  "offline-never": JSON.stringify({ checked: 0, count: 0, failed: true, offline: true, restart: false }),
  "offline-future": JSON.stringify({ checked: now + 3 * day, count: 0, failed: true, offline: true, restart: false }),
  // a check dated in the future (the clock was wrong before NTP set it): unknown, never a tick
  "future": JSON.stringify({ checked: now + 3 * day, count: 0, failed: false, restart: false }),
  "future-near": JSON.stringify({ checked: now + 60, count: 0, failed: false, restart: false }),
};
// how long the session has been awake (since login or the last resume): long, or just now
// (since login or the last resume): just now, three hours, more than a day
// "workday": a PC switched off every night, 8 hours since this morning's login; "evening": one
// that sleeps every night, 2 hours since this morning's wake
const awake = { "awake": 3 * 60 * 60, "woke": 5 * 60, "day": 25 * 60 * 60, "workday": 8 * 60 * 60, "evening": 2 * 60 * 60 };
for (const [name, text] of Object.entries(cases))
  for (const [when, seconds] of Object.entries(awake)) {
    const s = lib.barState(text, now, seconds);
    console.log(`${name}/${when} icon=${lib.iconName(s)} hidden=${lib.hidden(s, true)} shown=${!lib.hidden(s, false)}`);
  }
// how long the session has been awake, from "<graphical session start µs> <last resume µs> <now µs>"
// (CLOCK_MONOTONIC, which stops while the PC sleeps but keeps the time awake before it): since the
// later of the two
for (const [name, text] of Object.entries({
  "session-10min": "5000000000 0 5600000000\n",
  "session-2h": "5000000000 0 12200000000",
  "resumed-5min": "5000000000 90000000000 90300000000",   // 25 h awake, a sleep, 5 min since
  "resumed-before-login": "5000000000 4000000000 5600000000",
  "resume-future": "5000000000 99000000000 5600000000",
  "session-bad": "n/a",
  "session-empty": "",
  "session-zero": "0 0 5600000000",
  "session-two-numbers": "5000000000 5600000000",
}))
  console.log(`${name} awake=${lib.awakeSeconds(text)}`);
// the widget's minute tick: one far later than a minute means the PC slept, and the session counts
// as just woken; otherwise it keeps its start
for (const [name, gap] of Object.entries({ "tick-1min": 60, "tick-4min": 4 * 60, "tick-10min": 10 * 60, "tick-8h": 8 * 3600 }))
  console.log(`${name} awakeSince=${lib.awakeSinceAfterTick(1000, now - gap, now) === now ? "now" : "kept"}`);
// the widget's sessionClock, run as the widget runs it: with a systemctl that answers
// the graphical session's start and the last wake, and with the system's own
const { execFileSync } = require("child_process");
const os = require("os"), path = require("path");
const cmd = lib.sessionClockCommand;
const fake = fs.mkdtempSync(path.join(os.tmpdir(), "systemctl-"));
// a systemctl that answers only the exact questions: the graphical session started 1 s after boot,
// and the PC last woke from sleep at $RESUME µs (0: never)
fs.writeFileSync(path.join(fake, "systemctl"),
  '#!/bin/sh\ncase "$*" in\n' +
  '"--user show -p ActiveEnterTimestampMonotonic --value graphical-session.target") echo 1000000 ;;\n' +
  '"show -p ActiveExitTimestampMonotonic --value sleep.target") echo "$RESUME" ;;\n' +
  'esac\n', { mode: 0o755 });
const run = (env) => {
  try { return execFileSync(cmd[0], cmd.slice(1), { env, encoding: "utf8" }); } catch (e) { return e.stdout || ""; }
};
const fakeOut = run({ ...process.env, PATH: fake + ":" + process.env.PATH, RESUME: "0" });
console.log(`clock-fake awake=${lib.awakeSeconds(fakeOut)} text=${JSON.stringify(fakeOut.trim())}`);
const resumedOut = run({ ...process.env, PATH: fake + ":" + process.env.PATH, RESUME: "3000000" });
const a = lib.awakeSeconds(fakeOut), b = lib.awakeSeconds(resumedOut);
console.log(`clock-fake-resumed awake=${b} since-login-minus-since-resume=${a !== null && b !== null ? a - b : "null"}`);
const realOut = run(process.env);
console.log(`clock-real awake=${lib.awakeSeconds(realOut)} text=${JSON.stringify(realOut.trim())}`);
