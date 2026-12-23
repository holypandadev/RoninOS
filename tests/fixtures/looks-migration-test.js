// DMS rewrites older settings when it starts (SettingsStore.js). RoninHub knows the look in use by comparing
// its keys with the settings, so what the defaults and the looks say must be what DMS leaves there.
// Usage: node looks-migration-test.js <DMS's Common folder> <default settings.json> <look.json>...
const fs = require("fs"), path = require("path"), vm = require("vm");
const [common, defaults, ...looks] = process.argv.slice(2);
function load(file) {
    const ctx = { console: { log() {}, info() {}, warn() {} } };
    vm.createContext(ctx);
    let src = fs.readFileSync(file, "utf8").replace(/^\.pragma library$/m, "");
    src = src.replace(/^\.import "([^"]+)" as (\w+)$/gm, (_, f, name) => {
        ctx[name] = load(path.join(path.dirname(file), f));
        return "";
    });
    vm.runInContext(src, ctx);
    return ctx;
}
const version = +/settingsConfigVersion: (\d+)/.exec(fs.readFileSync(path.join(common, "SettingsData.qml"), "utf8"))[1];
const store = load(path.join(common, "settings", "SettingsStore.js"));
const dock = load(path.join(common, "settings", "DockConfig.js"));
const read = f => JSON.parse(fs.readFileSync(f, "utf8"));
// As RoninHub compares them (jsonMatches in jsonfile.cpp): what DMS adds to an object doesn't count, a list is whole
const sorted = v => Array.isArray(v) ? v.map(sorted) : v && typeof v === "object"
    ? Object.fromEntries(Object.keys(v).sort().map(k => [k, sorted(v[k])])) : v;
const matches = (have, want) => want === null ? have === undefined || have === null
    : typeof want === "object" && !Array.isArray(want)
        ? !!have && typeof have === "object" && Object.keys(want).every(k => matches(have[k], want[k]))
        : JSON.stringify(sorted(have)) === JSON.stringify(sorted(want));
const at = (s, key) => {
    const [top, id] = key.split("/");
    return id === undefined ? s[top] : (s[top] || []).find(e => e.id === id);
};
let bad = 0;
for (const f of looks) {
    const s = read(defaults), keys = read(f).keys;
    for (const [key, value] of Object.entries(keys)) {
        const [top, id] = key.split("/");
        if (id === undefined) s[top] = value;
        else s[top] = (s[top] || []).map(e => e.id === id ? value : e);
    }
    const after = JSON.parse(JSON.stringify(store.migrateToVersion(JSON.parse(JSON.stringify(s)), version) || s));
    if (after.dockConfigs) after.dockConfigs = dock.normalize(after.dockConfigs, {});   // as when DMS reads them
    if (after.configVersion !== version) { console.log(`${f}: not taken to version ${version}`); bad++; }
    for (const [key, value] of Object.entries(keys)) {
        const now = at(after, key);
        if (matches(now, value)) continue;
        bad++;
        console.log(`${f}: DMS changes ${key}`);
        if (value && typeof value === "object")
            for (const k of Object.keys(value))
                if (!matches(now?.[k], value[k])) console.log(`  ${k}: ${JSON.stringify(value[k])} -> ${JSON.stringify(now?.[k])}`);
    }
}
process.exit(bad ? 1 : 0);
