// What Settings' keyboard writes for Hyprland: the lines of inputLines(), taken from the shell's own file (argv 2)
const text = require("fs").readFileSync(process.argv[2], "utf8");
const take = name => {
    const from = text.indexOf(`    function ${name}(`);
    if (from < 0) throw new Error(`no ${name}`);
    return text.slice(from, text.indexOf("\n    }\n", from) + 6);
};
const lines = new Function(`const hyprSupports = () => true, hyprScrollMethod = () => "", hyprIntModes = () => true;
${take("luaString")}\n${take("luaTable")}\n${take("inputLines")}\nreturn inputLines;`)();
const nothing = { focusFollowsMouse: -1, mouseAccelSpeed: 0, mouseAccelProfile: "default", mouseScrollFactor: 1, touchpadScrollFactor: 1 };
const keyboard = s => lines(new Proxy({ ...nothing, ...s }, { get: (o, k) => k in o ? o[k] : k.endsWith("ToOutput") || k.startsWith("keyboard") ? "" : undefined }))
    .filter(l => /^kb_(layout|variant)/.test(l)).join(" ");
for (const [what, s] of [["layout", { keyboardLayouts: "latam" }], ["both", { keyboardLayouts: "es", keyboardVariants: "cat" }],
    ["variant", { keyboardVariants: "cat" }], ["none", {}], ["model", { keyboardModel: "pc105" }]])
    console.log(`${what}: ${keyboard(s)}`);
