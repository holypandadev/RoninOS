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
for (const [name, text] of Object.entries(cases)) {
  const s = lib.barState(text, now);
  console.log(`${name} icon=${lib.iconName(s)} hidden=${lib.hidden(s, true)} shown=${!lib.hidden(s, false)}`);
}
