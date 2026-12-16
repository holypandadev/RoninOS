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
};
// how long the session has been awake (since login or the last resume): long, or just now
const awake = { "awake": 3 * 60 * 60, "woke": 5 * 60 };
for (const [name, text] of Object.entries(cases))
  for (const [when, seconds] of Object.entries(awake)) {
    const s = lib.barState(text, now, seconds);
    console.log(`${name}/${when} icon=${lib.iconName(s)} hidden=${lib.hidden(s, true)} shown=${!lib.hidden(s, false)}`);
  }
// how long the session has been awake, from "<session start µs> <now µs>" (both CLOCK_MONOTONIC)
for (const [name, text] of Object.entries({
  "session-10min": "5000000000 5600000000\n",
  "session-2h": "5000000000 12200000000",
  "session-bad": "n/a",
  "session-empty": "",
  "session-zero": "0 5600000000",
}))
  console.log(`${name} awake=${lib.awakeSeconds(text)}`);
