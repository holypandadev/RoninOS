// Which window asks for the keyboard with the dock in each state: the expressions of the five files that decide it,
// for the dock inside the frame and for the one in its own window. Usage: node dock-keyboard-test.js /usr/share/quickshell/dms
const fs = require('node:fs'), q = process.argv[2];
const read = f => fs.readFileSync(`${q}/Modules/${f}`, 'utf8');
const files = { apps: read('DBar/Widgets/AppsDock.qml'), body: read('Dock/DockBody.qml'), dock: read('Dock/Dock.qml'), host: read('Frame/FrameDockHost.qml'), frame: read('Frame/FrameWindow.qml') };
const evaluate = (code, scope) => new Function('scope', `with (scope) { return (${code}) }`)(scope);
// the one-line properties of a file, as getters
const lines = (o, src, names) => { for (const n of names) { const m = src.match(new RegExp(`^ +readonly property bool ${n}: ([^{\\n]+)$`, 'm')); if (m) Object.defineProperty(o, n, { get: () => evaluate(m[1], o) }); } return o; };
const focus = src => { const m = src.match(/^ +WlrLayershell\.keyboardFocus: (.+)$/m); if (!m) throw new Error('no keyboardFocus'); return m[1]; };
const WlrKeyboardFocus = { None: 'none', OnDemand: 'on demand', Exclusive: 'exclusive' };

function ask(state, inFrame) {
  const apps = lines({ appMenu: { visible: !!state.menu }, trashMenu: { visible: !!state.trash }, stripItem: { requestDockShow: !!state.preview, draggedIndex: state.drag ? 1 : -1 } }, files.apps, ['menuOpen', 'interactionActive']);
  const body = lines({ editMode: !!state.edit, expansionOwner: state.widget ? {} : null, widgetStrip: { interactionActive: false }, appProvider: { item: state.noApps ? null : apps } }, files.body, ['interactionActive', 'wantsKeyboard']);
  if (!inFrame) return [evaluate(focus(files.dock), { WlrKeyboardFocus, PopoutManager: { screenshotActive: false }, body }), body.interactionActive];
  const repeater = { revision: 0, count: 2, itemAt: i => i ? { body } : null };
  for (const m of files.host.matchAll(/^ {8}readonly property bool (any\w+): \{\n([\s\S]*?)^ {8}\}/gm)) repeater[m[1]] = new Function('scope', `with (scope) {${m[2]}}`)(repeater);
  const item = lines({ dockRepeater: repeater }, files.host, ['interactionActive', 'wantsKeyboard']);
  return [evaluate(focus(files.frame), { WlrKeyboardFocus, win: { _dockEditActive: !!state.edit }, islandChrome: { keyboardFocusPolicy: 'none' }, frameDockHostLoader: { item } }), item.interactionActive];
}

const cases = [
  ['at rest', {}, 'none', false], ['without apps', { noApps: 1 }, 'none', false],
  ['a menu or a folder open', { menu: 1 }, 'none', true], ['the trash menu open', { trash: 1 }, 'none', true],
  ['dragging out of an open folder', { menu: 1, drag: 1 }, 'none', true],
  ['dragging an icon', { drag: 1 }, 'on demand', true], ['the strip asks to stay shown', { preview: 1 }, 'on demand', true],
  ['a widget open', { widget: 1 }, 'on demand', true], ['being edited', { edit: 1 }, 'exclusive', true],
];
let wrong = 0;
for (const inFrame of [true, false]) for (const [name, state, keyboard, active] of cases) {
  const got = ask(state, inFrame);
  if (got[0] !== keyboard || got[1] !== active) { wrong++; console.log(`${inFrame ? 'in the frame' : 'own window'}, ${name}: ${got}, expected ${[keyboard, active]}`); }
}
console.log(`dock states: ${2 * cases.length}, wrong: ${wrong}`);
process.exit(wrong ? 1 : 0);
