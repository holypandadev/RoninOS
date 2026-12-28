// The dock's own functions for moving an icon (ApplicationStrip.qml, SurfaceStrip.qml), with a dock of
// launcher, five pins (the last one a folder) and trash. Usage: node dock-drag-test.js /usr/share/quickshell/dms
const fs = require('node:fs'), vm = require('node:vm'), q = process.argv[2];
const read = f => fs.readFileSync(`${q}/${f}`, 'utf8');
const js = f => { const c = vm.createContext({ console }); vm.runInContext(read(f).replace(/^\s*\.(pragma|import).*$/gm, ''), c); return c; };
const DockConfig = js('Common/settings/DockConfig.js'), AppFolders = js('Common/settings/AppFolders.js');
const body = (f, name) => {
  const m = read(f).match(new RegExp(`^    function ${name}\\((.*?)\\) \\{\\n([\\s\\S]*?)^    \\}`, 'm'));
  return m && { args: m[1], code: m[2] };
};
const bind = (o, f, names) => { for (const n of names) { const b = body(f, n); if (b) o[n] = new Function('self', `with (self) { return function (${b.args}) {\n${b.code}} }`)(o); } };
const SIZE = 42, GAP = 8, STEP = SIZE + GAP, WIDTH = 7 * STEP - GAP, HOLD = 250;

function dock({ rtl = false, vertical = false } = {}) {
  const pin = (id, type = 'app') => ({ appId: id, isPinned: true, type: type === 'folder' ? 'folder' : 'pinned', folderDropItem: { id, type } });
  const pins = [pin('a'), pin('b'), pin('c'), pin('d'), pin('f', 'folder')];
  const strip = {
    DockConfig, I18n: { isRtl: rtl }, vertical, scroll: { contentWidth: WIDTH, contentItem: 0 }, contains: p => p.on,
    model: [{ widgetId: 'launcher' }, ...pins.map((appData, appIndex) => ({ widgetId: 'application', appIndex, appData })), { widgetId: 'trash' }],
    sizes: Array(7).fill(SIZE), participating: Array(7).fill(true), allocated: { gaps: [] }, allocatedSizes: Array(7).fill(SIZE),
    alignOffset: 0, spacing: GAP, expansionRatio: 1, draggingIndex: -1, targetIndex: -1,
    get order() { return DockConfig.move(this.model.map((_, i) => i), this.draggingIndex, this.targetIndex); },
    get positions() { return this.layoutPositions(this.model.map((_, i) => i)); },
    get previewPositions() { return this.layoutPositions(this.order); },
  };
  strip.root = strip;
  bind(strip, 'Modules/SurfaceWidgets/SurfaceStrip.qml', ['layoutPositions', 'positionAt', 'appSlot', 'contentPosition', 'overSlot', 'dropIndex', 'centerDropIndex']);
  let now = 0, due = Infinity;
  const app = {
    DockConfig, AppFolders, items: pins, mixedStrip: strip, contextMenu: { updateFolderDrop: () => app.over ? 'f' : '' }, over: false, draggedIndex: -1, mixedDropIndex: -1, folderDropIndex: -1, folderCandidate: -1, did: 'nothing',
    folderDwell: { stop() { due = Infinity; }, restart() { due = now + HOLD; } },
    folderDrop: { schedule() { app.did = `folder ${this.sourceId}+${this.targetId}`; } },
    settleDrag: f => f(), movePinnedApp(from, to) { app.did = `move ${to - from}`; },
  };
  app.root = app;
  bind(app, 'Modules/SurfaceWidgets/ApplicationStrip.qml', ['updateMixedDrag', 'finishDrag', 'dropTarget']);
  // where a place along the dock is on the screen, and back
  const point = p => { const x = rtl ? WIDTH - p : p; return vertical ? { x: 20, y: p } : { x, y: 20 }; };
  const item = { mapToItem: (_, x, y) => ({ x, y, on: Math.min(x, y) >= 0 && Math.max(x, y) <= WIDTH && (vertical ? x : y) <= SIZE }) };
  const pass = ms => { now += ms; if (now >= due) { due = Infinity; app.folderDropIndex = app.folderCandidate; } };
  // path: numbers are places relative to where it was taken (the pointer goes there by steps of 5), 'jump N', 'hold MS', 'open folder' (over the one that is open), 'out'
  return (id, grab, ...path) => {
    const i = pins.findIndex(p => p.appId === id), start = (i + 1) * STEP + SIZE / 2 + grab; let at = start, last;
    app.draggedIndex = i;
    const go = p => { at = p; const { x, y } = last = point(p); app.updateMixedDrag(item, x, y); pass(8); };
    for (const s of path) {
      if (typeof s === 'number') { const to = start + s, n = Math.max(1, Math.ceil(Math.abs(to - at) / 5)), from = at; for (let k = 1; k <= n; k++) go(from + (to - from) * k / n); }
      else if (s === 'open folder') { app.over = true; app.updateMixedDrag(item, last.x, last.y); pass(8); }
      else if (s.startsWith('jump')) { app.over = false; go(start + Number(s.slice(5))); }
      else if (s.startsWith('hold')) pass(Number(s.slice(5)));
      else { last = { x: 100, y: 300 }; if (vertical) last = { x: 300, y: 100 }; app.updateMixedDrag(item, last.x, last.y); pass(8); }
    }
    app.updateMixedDrag(item, last.x, last.y);   // as onReleased does
    app.finishDrag(i, app.dropTarget(-1));
    return app.did;
  };
}

const cases = [];
const add = (what, want, ...drag) => cases.push([what, want, drag]);
// 60 is over the neighbour, 80 is past it: it gives way and is drawn where the icon was
for (const far of [60, 80]) for (const grab of [-15, 0, 15]) for (const side of [1, -1]) {
  const w = `taken ${grab} from its center, ${far * side} and back`;
  add(`${w}, slowly`, 'nothing', 'c', grab, far * side, 0);
  add(`${w}, at once`, 'nothing', 'c', grab, far * side, 'jump 0');
  add(`${w}, at once and held`, 'nothing', 'c', grab, far * side, 'jump 0', 'hold 600');
}
for (const n of [6, 10]) for (const side of [1, -1]) add(`moved ${n * side} and held`, 'nothing', 'c', 0, n * side, 'hold 600');
add('held over the next one', 'folder b+c', 'b', 0, STEP, 'hold 300');
add('held over the one before', 'folder c+b', 'c', 0, -STEP, 'hold 300');
add('held over a folder', 'folder d+f', 'd', 0, STEP, 'hold 300');
add('held over the first', 'folder c+a', 'c', 0, -2 * STEP, 'hold 300');
add('over the next one, then back at once', 'nothing', 'b', 0, STEP, 'hold 300', 'jump 0');
for (const side of [1, -1]) {
  add(`${side} place`, `move ${side}`, 'c', 0, 70 * side);
  add(`${side} place, one jump`, `move ${side}`, 'c', 0, `jump ${70 * side}`);
}
add('2 places', 'move 2', 'b', 0, 120);
add('-2 places', 'move -2', 'd', 0, -120);
add('to the end', 'move 4', 'a', 0, 4 * STEP + 18);
add('to the end, over the trash', 'move 4', 'a', 0, 5 * STEP);
add('to the start', 'move -4', 'f', 0, -4 * STEP - 18);
add('to the start, over the launcher', 'move -4', 'f', 0, -5 * STEP);
add('the first, a little and back', 'nothing', 'a', 0, 30, 0);
add('the last, a little and back', 'nothing', 'f', 0, 30, 0);
add('dropped out of the dock', 'nothing', 'c', 0, 60, 'out');
add('over an open folder, then back in place', 'nothing', 'c', 0, 20, 'open folder', 'jump 0');
add('over an open folder, then one place on', 'move 1', 'c', 0, 20, 'open folder', 'jump 70');
add('dropped in an open folder', 'folder c+f', 'c', 0, 20, 'open folder');

let bad = 0;
for (const [name, o] of [['horizontal', {}], ['right to left', { rtl: true }], ['vertical', { vertical: true }]])
  for (const [what, want, drag] of cases) {
    const got = dock(o)(...drag);
    if (got !== want) { bad++; console.log(`${name}: ${what}: ${got}, not ${want}`); }
  }
console.log(`dock drags: ${3 * cases.length}, wrong: ${bad}`);
process.exit(bad ? 1 : 0);
