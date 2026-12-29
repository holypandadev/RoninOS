// lock-copy-test.js <copy|size|sample> <folder of the shell>: what the shell keeps of the wallpaper for the lock screen.
// Both the copy and the sample are taken a frame after they are asked for, and are black while the wallpaper is loading.
const [what, dir] = process.argv.slice(2);
const read = name => require("fs").readFileSync(`${dir}/${name}.qml`, "utf8");
// a function, handler or timer's body as it is written, up to the end that its indentation gives
const cut = (src, from) => {
    const i = src.indexOf(from);
    if (i < 0) return "";
    const line = src.slice(src.lastIndexOf("\n", i) + 1, src.indexOf("\n", i)), end = "\n" + line.match(/^ */)[0] + "}\n";
    return line.endsWith("{") ? src.slice(i, src.indexOf(end, i) + end.length) : line.trim() + "\n";
};
const body = (src, name) => cut(src, name + ": ").replace(name + ": ", "") || "{}";
// a readonly property's expression; undefined where there is no such property
const bound = (src, name) => (src.match(new RegExp(`readonly property \\w+ ${name}: (.*)`)) || [])[1];

if (what === "copy") {
    const src = read("Modules/Lock/LockBackgroundBaker");
    const run = meanwhile => {
        const frames = [];
        let last = "nothing kept";
        const s = { ready: true, busy: false, renderKey: "a", path: "", roninosLapses: 0, Qt: { size: () => null }, baked() {}, failed() {},
            sourceItem: { width: 2560, height: 1440, grabToImage: done => frames.push(done) } };
        Object.defineProperty(s, "wanted", { get: () => s.ready });
        const f = new Function("s", `with (s) { ${cut(src, "function bake() {")}\n return { bake, ready: () => ${body(src, "onReadyChanged")} }; }`)(s);
        const load = yes => { s.ready = yes; f.ready(); if (yes) f.bake(); };
        f.bake();
        for (let n = 0; frames.length && n < 9; n++) {
            const after = meanwhile(n, load, s), good = s.ready;
            after?.();
            frames.shift()({ saveToFile: () => { last = good ? "kept" : "BLACK kept"; return true; } });
        }
        return last;
    };
    const again = upto => (n, load) => { if (n < upto) { load(false); return () => load(true); } };
    console.log("nothing changes: " + run(() => {}));
    console.log("the wallpaper is loaded again: " + run(again(1)));
    console.log("twice: " + run(again(2)));
    console.log("another wallpaper: " + run((n, load, s) => { if (n === 0) { s.renderKey = "b"; load(false); return () => load(true); } }));
    console.log("it never loads again: " + run((n, load) => load(false)));
}

if (what === "size") {
    const src = read("Modules/Lock/LockPlacementPreparer");
    const sized = bound(src, "roninosSized") ?? "true";
    const ready = name => src.slice(src.indexOf(name + " {")).match(/\n *ready: (.*)/)[1];
    for (const [name, part] of [["copy", "LockBackgroundBaker"], ["sample", "LockBackgroundSampler"]]) {
        const taken = (w, h, screenW = 2560, screenH = 1440, locked = false) => {
            const s = { background: { width: w, height: h, ready: true }, IdleService: { isShellLocked: locked },
                scope: { modelData: { width: screenW, height: screenH }, sampleWanted: true, bakeWanted: true } };
            s.roninosScene = { roninosSized: new Function("s", `with (s) { return ${sized}; }`)(s) };
            return new Function("s", `with (s) { return ${ready(part)}; }`)(s) ? "taken" : "waits";
        };
        // 1366x768 at the three scales, the window rounded up and the screen down
        const scaled = x => taken(Math.ceil(1366 / x), Math.ceil(768 / x), Math.floor(1366 / x), Math.floor(768 / x));
        console.log(`${name}: 500x500 ${taken(500, 500)}, 1600x900 ${taken(1600, 900)}, 900x1600 ${taken(900, 1600, 1600, 900)}, 2560x1440 ${taken(2560, 1440)}, `
            + `1.25 ${scaled(1.25)}, 1.5 ${scaled(1.5)}, 1.6 ${scaled(1.6)}, locked ${taken(2560, 1440, 2560, 1440, true)}`);
    }
}

if (what === "sample") {
    const src = read("Modules/Lock/LockBackgroundSampler");
    const run = (meanwhile, beforeRead) => {
        const frames = [], due = [];
        let last = "nothing kept", drawn = null;
        const s = { ready: true, sourceVisible: true, busy: false, capturedKey: "", captureUrl: "", renderKey: "a", sampleWidth: 1, sampleHeight: 1, width: 1, height: 1,
            roninosLapses: 0, roninosCapturedLapses: 0, scale: 1, Qt: { size: () => null }, Placement: { luminance: r => r }, failed() {},
            schedule: { restart: () => { due[0] = true; } }, sourceItem: { width: 2560, height: 1440, grabToImage: done => frames.push(done) },
            isImageError: () => false, isImageLoaded: () => true, sampled: () => { last = drawn; s.ready = false; },
            getContext: () => ({ clearRect() {}, drawImage: url => { drawn = url.black ? "BLACK kept" : url.scale !== s.scale ? "CUT kept" : "kept"; }, getImageData: () => ({ data: [0, 0, 0, 255] }) }) };
        s.root = s;
        s.canvas = { available: true, loadImage() {}, unloadImage() {}, isImageLoaded: () => true, requestPaint: () => { s.paint = true; } };
        const stale = bound(src, "roninosStale");
        Object.defineProperty(s, "roninosStale", { get: () => new Function("s", `with (s) { return ${stale}; }`)(s) });
        const f = new Function("s", `with (s) { ${cut(src, "function finish() {")}\n s.finish = finish;
            return { take: () => ${body(src, "onTriggered")}, paint: () => ${body(src, "onPaint")}, ready: () => ${body(src, "onReadyChanged")}, scale: () => ${body(src, "onRoninosPixelRatioChanged")} }; }`)(s);
        const pc = { load: yes => { s.ready = yes; f.ready(); }, scale: x => { s.scale = x; f.scale(); }, key: k => { s.renderKey = k; due[0] = true; } };
        due[0] = true;
        for (let n = 0; n < 9 && (due.length || frames.length); n++) {
            if (due.pop()) f.take();
            if (!frames.length) continue;
            const after = meanwhile(n, pc), url = { black: !s.ready, scale: s.scale, toString: () => "url" };
            after?.();
            frames.shift()({ url });
            beforeRead?.(n, pc);
            if (s.paint) { s.paint = false; f.paint(); }
        }
        return last;
    };
    const none = () => {};
    console.log("nothing changes: " + run(none));
    console.log("the wallpaper is loaded again: " + run((n, pc) => { if (n === 0) { pc.load(false); return () => pc.load(true); } }));
    console.log("loaded again before it is read: " + run(none, (n, pc) => { if (n === 0) { pc.load(false); pc.load(true); } }));
    console.log("another scale before it is read: " + run(none, (n, pc) => { if (n === 0) pc.scale(1.25); }));
    console.log("another wallpaper: " + run((n, pc) => { if (n === 0) { pc.key("b"); pc.load(false); return () => pc.load(true); } }));
    console.log("it never loads again: " + run((n, pc) => pc.load(false)));
    console.log("one of before: " + (read("Services/LockPlacementService").includes("JSON.stringify([1, source,") ? "USED" : "not used"));
}
