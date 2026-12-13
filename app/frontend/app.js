'use strict';
// Songbindle window. Plain JS, no framework. All data comes from the Go side
// (window.go.ui.App.*); nothing here touches a drive. Text from music tags
// and file names is only ever put in the page with textContent (see h()).

const backend = () => window.go && window.go.ui && window.go.ui.App;

// Screens pass optional parts as `cond ? el : null`. The DOM's own append and
// replaceChildren would print those as the text "null", so drop them first.
for (const name of ['append', 'prepend', 'replaceChildren']) {
  const orig = Element.prototype[name];
  Element.prototype[name] = function (...nodes) {
    return orig.apply(this, nodes.filter(n => n != null && n !== false));
  };
}

// Wails attaches window.go shortly after the page loads, so the first calls
// wait for it instead of failing straight away.
let backendReady = null;
function waitBackend(timeoutMs = 5000) {
  if (backend()) return Promise.resolve(backend());
  if (!backendReady) {
    backendReady = new Promise((resolve, reject) => {
      const t0 = Date.now();
      const tick = () => {
        if (backend()) return resolve(backend());
        if (Date.now() - t0 > timeoutMs) {
          backendReady = null;
          return reject('The Songbindle backend is not running (open this page through the app).');
        }
        setTimeout(tick, 50);
      };
      tick();
    });
  }
  return backendReady;
}

async function call(name, ...args) {
  const b = await waitBackend();
  return b[name](...args);
}

// h builds an element: h('div', {class:'x', onclick:fn}, child, 'text', ...).
function h(tag, attrs, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v === false || v == null) continue;
    if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (k === 'class') el.className = v;
    else if (k === 'value') el.value = v;
    else if (k === 'checked' || k === 'disabled' || k === 'hidden' || k === 'selected') el[k] = !!v;
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const kid of kids.flat()) {
    if (kid == null || kid === false) continue;
    el.append(kid.nodeType ? kid : document.createTextNode(String(kid)));
  }
  return el;
}

const fmt = n => Number(n || 0).toLocaleString('en-US');
function bytes(n) {
  if (!n) return '0 GB';
  const gb = n / 1e9;
  return gb >= 100 ? Math.round(gb) + ' GB' : gb >= 1 ? gb.toFixed(1) + ' GB' : Math.round(n / 1e6) + ' MB';
}
const msg = e => (e && e.message) || String(e);

const state = {
  screen: 'albums',
  ready: false,          // the drives have been looked at once
  scanned: new Set(),    // storage roots whose tags were read in this session
  storages: [],
  root: localStorage.getItem('root') || '',
  info: null,
  settings: null,
  styleSet: false,
  edit: null,     // smart playlist editor: {file, idx, saved}
  plan: null,     // last reviewed plan
  wrote: null,    // result of the last write
  probe: { step: 1, ticks: {}, variants: null, choice: null, saved: false, removed: null },
};

let renderId = 0; // a screen render that finds a newer renderId stops

// The five places in the menu and the screens inside each. A section with tabs
// shows them beside its name. "changes" is opened from the bundle panel.
const SECTIONS = [
  { id: 'music', label: 'Music', icon: 'music', tabs: [['albums', 'Albums'], ['artists', 'Artists'], ['songs', 'Songs'], ['onplayer', 'On the player']] },
  { id: 'playlists', label: 'Playlists', icon: 'list', screens: ['playlists', 'taste'] },
  { id: 'lyrics', label: 'Lyrics and covers', icon: 'words', screens: ['extras'] },
  { id: 'player', label: 'Player', icon: 'player', tabs: [['device', 'Overview'], ['probe', 'Playlist format'], ['mods', 'Mods']] },
  { id: 'settings', label: 'Settings', icon: 'gear', screens: ['settings'] },
  { id: 'changes', label: 'What will change', noDock: true, hidden: true, tabs: [['sync', 'Songs'], ['write', 'Playlists']] },
];
const sectionOf = id => SECTIONS.find(s => (s.screens || s.tabs.map(t => t[0])).includes(id));
const lastTab = {}; // section -> the tab it was left on

const ICONS = {
  music: '<path d="M9 18V6l10-2v12"/><circle cx="6.5" cy="18" r="2.5"/><circle cx="16.5" cy="16" r="2.5"/>',
  list: '<path d="M4 6h12M4 12h12M4 18h7"/><path d="m16 15 5 3-5 3z"/>',
  words: '<path d="M5 5h14v10h-7l-4 4v-4H5z"/><path d="M9 9h6M9 12h3"/>',
  player: '<rect x="6" y="3" width="12" height="18" rx="2.5"/><path d="M9 6.5h6v5H9z"/><circle cx="12" cy="16.5" r="1.8"/>',
  gear: '<path d="M4 7h9M17 7h3M4 17h3M11 17h9"/><circle cx="15" cy="7" r="2"/><circle cx="9" cy="17" r="2"/>',
  find: '<circle cx="11" cy="11" r="6"/><path d="m16 16 4 4"/>',
  tick: '<path d="m5 12.5 4.5 4.5L19 7.5"/>',
  plus: '<path d="M12 5v14M5 12h14"/>',
  dash: '<path d="M6 12h12"/>',
  rule: '<path d="M4 6h16M7 12h10M10 18h4"/>',
  hand: '<path d="M4 7h10M4 12h10M4 17h6"/><path d="M18 10v8M14 14h8"/>',
};
// icon draws one of the line icons above (fixed markup, no text from files).
function icon(name, size) {
  return new DOMParser().parseFromString('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="' + size + '" height="' + size + '" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' + ICONS[name] + '</svg>', 'image/svg+xml').documentElement;
}

function storageName(s) {
  if (s.kind === 'internal') return 'Internal memory';
  if (s.kind === 'microsd') return 'microSD card';
  return s.label || s.root;
}
const current = () => state.storages.find(s => s.root === state.root) || null;

function renderNav() {
  const here = sectionOf(state.screen).id;
  document.getElementById('nav').replaceChildren(...SECTIONS.filter(s => !s.hidden).map(s =>
    h('button', { class: 'nav' + (here === s.id ? ' on' : ''), type: 'button', 'aria-current': here === s.id ? 'page' : null, onclick: () => showScreen(here === s.id ? (s.screens || [s.tabs[0][0]])[0] : lastTab[s.id] || (s.screens || [s.tabs[0][0]])[0]) },
      icon(s.icon, 20), h('span', null, s.label))));
  dockDraw();
}

function showScreen(screen) {
  state.screen = screen;
  const sec = sectionOf(screen);
  if (sec.tabs) lastTab[sec.id] = screen;
  renderNav();
  const main = document.getElementById('main');
  const my = ++renderId;
  main.replaceChildren();
  const fn = { albums: viewAlbums, artists: viewArtists, songs: viewSongs, onplayer: viewOnPlayer, playlists: viewPlaylists, taste: viewTaste, extras: viewExtras, device: viewDevice, probe: viewProbe, mods: viewMods, settings: viewSettings, sync: viewSync, write: viewWrite }[screen];
  fn(main, () => my === renderId).catch(e => {
    if (my === renderId) main.replaceChildren(h('div', { class: 'content' }, h('div', { class: 'err', role: 'alert' }, msg(e))));
  });
}

// frame lays out head + content (+ foot) in main and returns the parts. A
// section with tabs shows its own name and the tabs instead of title.
function frame(main, title, ...headExtras) {
  const sec = sectionOf(state.screen);
  const tabs = sec.tabs ? h('div', { class: 'seg tabs', role: 'group', 'aria-label': sec.label }, sec.tabs.map(([id, label]) =>
    h('button', { type: 'button', class: id === state.screen ? 'on' : '', 'aria-pressed': String(id === state.screen), onclick: () => showScreen(id) }, label))) : null;
  const head = h('div', { class: 'head' }, h('h1', null, sec.tabs ? sec.label : title), tabs, h('span', { class: 'sp' }), ...headExtras);
  const content = h('div', { class: 'content' });
  main.replaceChildren(head, content);
  return { head, content };
}

function busy(text) { return h('div', { class: 'busy', role: 'status' }, h('i'), text); }

function needStorage(content) {
  if (current()) return false;
  content.replaceChildren(h('div', { class: 'empty' },
    'No player is connected. ',
    h('button', { class: 'btn', type: 'button', onclick: () => showScreen('device') }, 'Find the player')));
  return true;
}

function storagePicker(onchange) {
  if (state.storages.length < 2) return null;
  return h('div', { class: 'seg', role: 'group', 'aria-label': 'Storage' },
    state.storages.map(s => h('button', { type: 'button', class: s.root === state.root ? 'on' : '', onclick: () => { chooseStorage(s.root); onchange(); } }, storageName(s))));
}

function chooseStorage(root) {
  state.root = root;
  try { localStorage.setItem('root', root); } catch (e) { /* storage may be unavailable */ }
  state.plan = null; state.wrote = null;
  dock.pls = null; dock.err = ''; dock.done = '';
  renderNav();
  dockKick();
  dockPlaylists();
}

async function refreshStorages() {
  state.storages = (await call('Storages')) || [];
  if (!state.storages.some(s => s.root === state.root)) state.root = state.storages.length ? state.storages[0].root : '';
  const rv = await call('Rules');
  state.settings = await call('Settings');
  state.styleSet = !!(rv.file && rv.file.style);
  if (!state.edit) state.edit = { file: rv.file, idx: rv.file.playlists.length ? 0 : -1, saved: JSON.stringify(rv.file) };
  state.ready = true;
  renderNav();
}

// scanPlayer reads the tags of the songs on the player (kept until refresh).
async function scanPlayer(refresh) {
  const root = state.root;
  const sum = await call('ScanLibrary', root, refresh);
  const first = !state.scanned.has(root);
  state.scanned.add(root);
  if (first || refresh) dockPlaylists();
  return sum;
}

/* ---------------------------------------------------------------- Device */

async function viewDevice(main, live) {
  const rescan = h('button', { class: 'btn', type: 'button', onclick: () => showScreen('device') }, 'Rescan');
  const pick = h('button', { class: 'btn', type: 'button', onclick: async () => {
    try { const s = await call('PickFolder'); if (s) { await refreshStorages(); chooseStorage(s.root); showScreen('device'); } } catch (e) { alert(msg(e)); }
  } }, 'Pick folder…');
  const { content } = frame(main, 'Player', rescan, pick);
  content.append(busy('Reading the drives'));
  await refreshStorages();
  if (!live()) return;
  const ss = state.storages;

  const grid = h('div', { class: 'stores' },
    h('div', { class: 'devcard' }, h('div', { class: 'dev-big' }, deviceSVG(deviceFor(current()).body, deviceFor(current()).colour)), h('b', { class: 'dn' }, deviceFor(current()).name)),
    ss.map(storeCard));
  content.replaceChildren(
    ss.length ? grid : h('div', { class: 'empty' },
      h('div', { class: 'dev-big', style: 'margin:0 auto 16px' }, deviceSVG('none', 'black')),
      h('p', null, 'Connect the player over USB (as a drive), or pick its folder by hand.'),
      h('p', { class: 'note' }, 'Songbindle looks for a drive with a MUSIC folder: drive letters on Windows, /Volumes on macOS, /media/$USER and /run/media/$USER on Linux.')),
    h('p', { class: 'note' }, 'A playlist can only list tracks from its own storage, so Songbindle builds each storage separately. Playlists marked foreign were not written by Songbindle and are never changed.'),
    playerStatusCard(),
    ss.length ? styleCta() : null,
    ss.length ? await scrobbleCards() : null);
}

function storeCard(s) {
  const used = s.totalBytes ? Math.round(100 * (s.totalBytes - s.freeBytes) / s.totalBytes) : 0;
  const mine = s.playlists.filter(p => p.owned).length;
  return h('div', { class: 'card store' + (s.root === state.root ? ' sel' : '') },
    h('div', { style: 'display:flex;align-items:center;gap:10px;flex-wrap:wrap' },
      h('h3', null, storageName(s)),
      h('span', { class: 'pill mute' }, (s.label ? s.label + ' · ' : '') + s.root),
      s.kind === 'unknown' ? h('span', { class: 'pill warn', title: 'Songbindle guesses internal memory from the volume label WALKMAN' }, 'Not sure which') : null),
    s.error ? h('div', { class: 'err' }, s.error) : null,
    !s.musicDir ? h('div', { class: 'note', style: 'margin:0' }, 'This folder has no MUSIC folder.') : null,
    h('div', { class: 'stats' },
      h('div', null, h('span', { class: 'label' }, 'Tracks'), h('b', null, fmt(s.tracks))),
      h('div', null, h('span', { class: 'label' }, 'Free'), h('b', null, bytes(s.freeBytes))),
      h('div', null, h('span', { class: 'label' }, 'Of'), h('b', null, bytes(s.totalBytes)))),
    storageBar(s),
    h('div', null,
      h('span', { class: 'label' }, 'Playlists on this storage · ' + s.playlists.length + (mine ? ' · ' + mine + ' by Songbindle' : '')),
      s.playlists.length ? s.playlists.map(p => h('div', { class: 'pl', title: p.rel },
        h('span', { class: 'pill' + (p.owned ? '' : ' mute') }, p.owned ? 'Songbindle' : 'Foreign'),
        h('span', null, p.name), h('span', { class: 'num' }, fmt(p.tracks)))) : h('div', { class: 'note' }, 'None yet.')),
    learningCard(s),
    s.root === state.root
      ? h('span', { class: 'pill' }, 'In use')
      : h('button', { class: 'btn', type: 'button', onclick: () => { chooseStorage(s.root); showScreen('device'); } }, 'Use this storage'));
}

function styleCta() {
  if (state.styleSet) {
    return h('div', { class: 'cta ok' }, h('span', { class: 'led' }),
      h('div', null, h('b', null, 'Playlist format set'), h('p', null, 'The spelling found by the probe is saved and used for every build.')),
      h('button', { class: 'btn', type: 'button', onclick: () => showScreen('probe') }, 'Run the probe again'));
  }
  return h('div', { class: 'cta' }, h('span', { class: 'led warn' }),
    h('div', null, h('b', null, 'Playlist format not verified on this player'),
      h('p', null, 'The firmware’s accepted spelling (extension, BOM, slashes, paths) is not known yet. Songbindle writes ten test playlists and asks which ones play.')),
    h('button', { class: 'btn pri', type: 'button', onclick: () => showScreen('probe') }, 'Run format probe'));
}

let fieldSpecs = null; // the condition fields a rule can use (see playlists.js)

/* ----------------------------------------------------------------- Write */

async function viewWrite(main, live) {
  const again = h('button', { class: 'btn', type: 'button', onclick: () => showScreen('write') }, 'Review again');
  const c = current();
  const { content } = frame(main, 'Playlists', storagePicker(() => showScreen('write')), again);
  if (needStorage(content)) return;
  content.append(busy('Comparing your rules with the player. Reading tags the first time can take a minute.'));
  const p = await call('ReviewPlan', state.root);
  state.scanned.add(state.root);
  if (!live()) return;
  state.plan = p;
  dock.pls = p.items.filter(i => i.status === 'new' || i.status === 'updated'); dock.plsKey = state.root;
  state.wrote = null;
  const groups = [
    ['new', 'New', '', '+', 'add-c'], ['updated', 'Updated', 'warn', '~', 'upd-c'], ['unchanged', 'Unchanged', 'mute', '=', 'same-c'],
    ['blocked', 'Not written: name taken', 'warn', '≠', 'same-c'], ['clash', 'Not written: two rules, one file', 'warn', '≠', 'same-c'], ['empty', 'Skipped: no track matches', 'mute', '–', 'same-c'], ['off', 'Not ticked: not written', 'mute', '–', 'same-c'],
  ];
  const left = h('div', null);
  for (const [st, label, cls, sym, symCls] of groups) {
    const its = p.items.filter(i => i.status === st);
    if (!its.length) continue;
    left.append(h('div', { class: 'card grp' },
      h('div', { class: 'gh' }, h('span', { class: 'pill ' + cls }, label), h('b', null, its.length + (its.length === 1 ? ' file' : ' files'))),
      its.map(i => h('div', { class: 'dl' }, h('span', { class: 'sym ' + symCls }, sym), h('span', { class: 'nm', title: i.rel }, i.rel.split('/').pop()), h('span', { class: 'sp' }),
        i.kind && i.kind !== 'smart' ? h('span', { class: 'pill mute' }, i.kind === 'taste' ? 'from taste' : 'manual') : null,
        i.missing ? h('span', { class: 'pill warn', title: 'Tracks in the list that are no longer on the drive are left out' }, i.missing + ' not on drive') : null,
        st === 'empty' || st === 'off' ? null : h('span', { class: 'num' }, fmt(i.tracks) + ' tracks'),
        i.cut ? h('span', { class: 'pill warn' }, 'Cut at 999 (' + fmt(i.matched) + ')') : null))));
  }
  if (!p.items.length) left.append(h('div', { class: 'empty' }, 'No playlists to write. Make one on the Playlists screen.'));

  const pending = p.items.filter(i => i.status === 'new' || i.status === 'updated').length;
  const where = p.dir ? p.dir + '/' : '(drive root)';
  const s = p.style;
  const styleText = [s.ext, s.bom ? 'BOM' : 'no BOM', s.fromRoot ? 'paths from root' : 'relative', s.backslash ? '\\' : '/', s.extended ? 'extended' : 'plain', s.crlf ? 'CRLF' : 'LF'].join(', ');
  const right = h('div', null,
    h('div', { class: 'card grp', style: 'border-color:var(--tape)' },
      h('div', { class: 'gh' }, h('span', { class: 'pill warn' }, 'Not touched'), h('b', null, p.foreign.length + ' foreign playlist' + (p.foreign.length === 1 ? '' : 's'))),
      p.foreign.map(f => h('div', { class: 'dl' }, h('span', { class: 'sym same-c' }, '≠'), h('span', { class: 'nm', title: f.rel }, f.name), h('span', { class: 'sp' }), h('span', { class: 'note', style: 'margin:0' }, 'not in .songbindle.json'))),
      h('div', { class: 'dl', style: 'color:var(--ink2)' }, 'Songbindle did not write these, so it leaves them alone. A playlist of yours with the same name as one of them is not written.')),
    h('div', { class: 'card', style: 'padding:14px' }, h('span', { class: 'label' }, 'Summary'),
      h('div', { class: 'kv mono', style: 'margin-top:10px' },
        h('span', null, 'writes'), h('span', null, pending + ' file' + (pending === 1 ? '' : 's') + ' in ' + where),
        h('span', null, 'record'), h('span', null, '.songbindle.json updated'),
        h('span', null, 'style'), h('span', null, styleText + (state.styleSet ? '' : ' (default, not verified)')),
        h('span', null, 'music files'), h('span', null, 'never modified'))));

  const status = h('span', null, 'Nothing has been written yet.');
  const led = h('span', { class: 'led' });
  const write = h('button', { class: 'btn led', type: 'button', disabled: pending === 0 }, pending ? 'Write ' + pending + ' playlist' + (pending === 1 ? '' : 's') : 'Nothing to write');
  const foot = h('div', { class: 'foot2' }, led, status, h('span', { class: 'sp' }), write);
  write.addEventListener('click', async () => {
    write.disabled = true;
    status.textContent = 'Writing…';
    try {
      const r = await call('WritePlan', p.id);
      state.wrote = r;
      status.textContent = 'Wrote ' + r.written.length + ' playlist' + (r.written.length === 1 ? '' : 's') + '. Eject the player and let it rebuild its database.';
      write.textContent = 'Written';
      state.plan = null; dock.pls = []; dock.done = '';
    } catch (e) {
      led.classList.add('warn');
      status.textContent = msg(e);
    }
  });
  content.replaceChildren(
    !state.styleSet ? h('div', { class: 'cta', style: 'margin:0 0 16px' }, h('span', { class: 'led warn' }),
      h('div', null, h('b', null, 'Playlist format not verified'), h('p', null, 'These playlists use the best-guess spelling. Run the format probe once to find what your player accepts.')),
      h('button', { class: 'btn', type: 'button', onclick: () => showScreen('probe') }, 'Run format probe')) : null,
    h('div', { class: 'review' }, left, right));
  main.append(foot);
}

/* ----------------------------------------------------------------- Probe */

async function viewProbe(main, live) {
  const pr = state.probe;
  const c = current();
  const { content } = frame(main, 'Playlist format', storagePicker(() => { resetProbe(); showScreen('probe'); }));
  if (needStorage(content)) return;
  if (!pr.variants) pr.variants = await call('ProbeVariants', state.root);
  if (!live()) return;
  const names = ['Write probes', 'Eject and rebuild', 'Tick what worked', 'Result'];
  const steps = h('div', { class: 'steps' }, names.map((n, i) => h('div', { class: 'step' + (pr.step > i + 1 ? ' done' : pr.step === i + 1 ? ' cur' : '') }, h('span', { class: 'n' }, i + 1), n)));
  const body = h('div', { class: 'col' });
  content.replaceChildren(steps, body);
  const next = n => () => { pr.step = n; showScreen('probe'); };
  const err = h('div', { class: 'err', role: 'alert', hidden: true });
  const fail = e => { err.hidden = false; err.textContent = msg(e); };

  if (pr.step === 1) {
    body.append(
      h('p', { style: 'margin:0;color:var(--ink2);max-width:70ch' }, 'The player’s firmware does not say which playlist spelling it accepts. Songbindle writes ten small test playlists to ' + storageName(c) + ', each spelled differently and all listing the same three tracks (one with an accented path, the deepest folder, the first track). You then see which ones play on the player.'),
      h('div', { class: 'card' }, pr.variants.map(v => h('div', { class: 'pr', style: 'grid-template-columns:48px 1fr' }, h('b', { class: 'num' }, v.id), h('span', null, v.about)))),
      err,
      h('div', { style: 'display:flex;gap:10px;align-items:center' },
        h('button', { class: 'btn led', type: 'button', onclick: async e => {
          e.target.disabled = true; err.hidden = true;
          try { await call('ProbeWrite', state.root); pr.step = 2; showScreen('probe'); } catch (x) { e.target.disabled = false; fail(x); }
        } }, 'Write ' + pr.variants.length + ' probes to ' + storageName(c)),
        h('button', { class: 'btn', type: 'button', onclick: next(3) }, 'I already did this'),
        h('span', { class: 'note', style: 'margin:0' }, 'Only the probe files and an answer sheet are written, and they are recorded in .songbindle.json so they can be removed.')));
  } else if (pr.step === 2) {
    body.append(
      h('p', { style: 'margin:0;max-width:70ch' }, 'Probes and SONGBINDLE PROBE KEY.txt are on the player. Now:'),
      h('ol', { style: 'margin:0;color:var(--ink2);line-height:1.8' },
        h('li', null, 'Eject the player and unplug it.'),
        h('li', null, 'Let the player rebuild its database (it does this when it starts after a USB connection).'),
        h('li', null, 'On the player, open Playlists. For each probe, note whether it appears and whether its tracks play.')),
      h('div', { style: 'display:flex;gap:10px' }, h('button', { class: 'btn', type: 'button', onclick: next(1) }, 'Back'), h('button', { class: 'btn pri', type: 'button', onclick: next(3) }, 'I have looked at the player')));
  } else if (pr.step === 3) {
    const rows = pr.variants.map(v => {
      const t = pr.ticks[v.id] || (pr.ticks[v.id] = { appeared: false, played: false });
      const ap = h('input', { type: 'checkbox', 'aria-label': v.id + ' appeared', checked: t.appeared });
      const pl = h('input', { type: 'checkbox', 'aria-label': v.id + ' played', checked: t.played });
      ap.addEventListener('change', () => { t.appeared = ap.checked; if (!ap.checked) { t.played = false; pl.checked = false; } });
      pl.addEventListener('change', () => { t.played = pl.checked; if (pl.checked) { t.appeared = true; ap.checked = true; } });
      return h('div', { class: 'pr' }, h('b', { class: 'num' }, v.id), h('span', null, v.about), h('label', { class: 'chk' }, ap), h('label', { class: 'chk' }, pl));
    });
    body.append(
      h('div', { style: 'color:var(--ink2);max-width:80ch' }, 'For each probe tick whether it appeared in the player’s Playlists and whether its tracks played.'),
      h('div', { class: 'card', style: 'overflow:auto' },
        h('div', { class: 'pr label' }, h('span', null, 'Probe'), h('span', null, 'Spelling'), h('span', { style: 'text-align:center' }, 'Appeared'), h('span', { style: 'text-align:center' }, 'Played')), rows),
      err,
      h('div', { style: 'display:flex;gap:10px' }, h('button', { class: 'btn', type: 'button', onclick: next(2) }, 'Back'), h('span', { class: 'sp' }),
        h('button', { class: 'btn pri', type: 'button', onclick: async () => {
          err.hidden = true;
          try { pr.choice = await call('ProbeChoose', state.root, probeResults()); pr.saved = false; pr.step = 4; showScreen('probe'); } catch (x) { fail(x); }
        } }, 'See result')));
  } else {
    const ch = pr.choice, s = ch.style;
    const saveBtn = h('button', { class: 'btn led', type: 'button', disabled: pr.saved }, pr.saved ? 'Saved' : 'Save as default style');
    saveBtn.addEventListener('click', async () => {
      try { await call('ProbeSave', state.root, probeResults()); pr.saved = true; state.styleSet = true; showScreen('probe'); } catch (x) { fail(x); }
    });
    const dirText = ch.dir === '' ? 'the MUSIC folder' : ch.dir === '.' ? 'the drive root' : ch.dir;
    body.append(h('div', { class: 'card result', style: 'max-width:560px' },
      h('span', { class: 'label' }, 'Probe ' + ch.id + ' is the one to use'),
      h('div', null, h('span', { class: pr.saved ? 'pill' : 'pill warn' }, h('span', { class: pr.saved ? 'led' : 'led warn' }), pr.saved ? 'Format set' : 'Not saved yet')),
      h('div', { class: 'kv mono' },
        ...[['ext', s.ext], ['bom', s.bom], ['backslash', s.backslash], ['fromRoot', s.fromRoot], ['extended', s.extended], ['crlf', s.crlf], ['playlist folder', dirText]]
          .flatMap(([k, v]) => [h('span', null, k), h('span', null, String(v))])),
      ch.notes.map(n => h('div', { class: 'note', style: 'margin:0' }, n)),
      err,
      saveBtn,
      pr.saved ? h('div', { style: 'display:flex;flex-direction:column;gap:8px' },
        h('div', { class: 'note', style: 'margin:0' }, 'Saved in the Songbindle config folder; every build now uses it.' + (pr.removed ? '' : ' The probe playlists are still on the player.')),
        pr.removed ? h('div', { class: 'note', style: 'margin:0' }, 'Removed ' + pr.removed.length + ' probe files.')
          : h('button', { class: 'btn', type: 'button', onclick: async () => { try { pr.removed = await call('ProbeRemove', state.root); showScreen('probe'); } catch (x) { fail(x); } } }, 'Remove the probes from the player')) : null,
      h('button', { class: 'btn', type: 'button', onclick: next(3) }, 'Back')));
  }
}

function probeResults() {
  return Object.entries(state.probe.ticks).map(([id, t]) => ({ id, appeared: t.appeared, played: t.played }));
}
function resetProbe() { state.probe = { step: 1, ticks: {}, variants: null, choice: null, saved: false, removed: null }; }

/* ------------------------------------------------------------------ Boot */

function applyTheme(mode) {
  const root = document.documentElement;
  if (mode === 'light' || mode === 'dark') root.setAttribute('data-theme', mode); else root.removeAttribute('data-theme');
  document.getElementById('theme').textContent = { auto: 'Theme: same as Windows', light: 'Theme: light', dark: 'Theme: dark' }[mode];
}

(async function boot() {
  let mode = 'auto';
  try { mode = localStorage.getItem('theme') || 'auto'; } catch (e) { /* ignore */ }
  applyTheme(mode);
  document.getElementById('theme').addEventListener('click', () => {
    mode = { auto: 'light', light: 'dark', dark: 'auto' }[mode];
    try { localStorage.setItem('theme', mode); } catch (e) { /* ignore */ }
    applyTheme(mode);
  });
  try { state.info = await call('Info'); document.getElementById('ver').textContent = 'v' + state.info.version; } catch (e) { /* shown by the first screen */ }
  showScreen('albums');
  try { await refreshStorages(); } catch (e) { state.ready = true; dock.err = msg(e); }
  showScreen('albums');
  dockKick();
  try { const sv = await call('Settings'); state.settings = sv; if (!sv.onboarded) await openWizard(); } catch (e) { /* Settings shows its own error */ }
})();


/* ------------------------------------------- Storage bar and player status */

// storageBar draws used/free for a storage, split into music, playlists,
// Language Study (LEARNING), other and free.
function storageBar(s) {
  const b = s.breakdown;
  if (!b || !b.total) return h('div', { class: 'meter', 'aria-label': 'Space unknown' }, h('i', { style: 'width:0%' }));
  const parts = [['Music', b.music, 'var(--led)'], ['Playlists', b.playlists, 'var(--tom)'], ['Language Study', b.learning, '#d9a13b'], ['Other', b.other, '#8aa39a'], ['Free', b.free, 'transparent']];
  const pct = n => Math.max(0, 100 * n / b.total);
  const used = Math.round(100 * (b.total - b.free) / b.total);
  return h('div', { class: 'sbar', 'aria-label': used + '% used' },
    h('div', { class: 'sbar-track', style: 'display:flex;height:10px;border-radius:5px;overflow:hidden;background:var(--line)' },
      parts.filter(p => p[0] !== 'Free').map(p => h('i', { title: p[0] + ' ' + bytes(p[1]), style: 'display:block;height:100%;width:' + pct(p[1]) + '%;background:' + p[2] }))),
    h('div', { class: 'sbar-key', style: 'display:flex;flex-wrap:wrap;gap:4px 14px;margin-top:6px;font-size:12px;color:var(--ink2)' },
      parts.map(p => h('span', null, p[0] !== 'Free' ? h('i', { style: 'display:inline-block;width:8px;height:8px;border-radius:2px;margin-right:5px;background:' + p[2] }) : null, p[0] + ' ' + bytes(p[1])))));
}

// playerStatusCard shows the firmware tag and battery. They are read in the
// background (Windows asks the system; other systems say unknown) so the page
// does not wait for them; in MTP mode there is no drive, and this still shows.
function playerStatusCard() {
  const body = h('div', { class: 'col', style: 'gap:6px' }, h('div', { class: 'note', style: 'margin:0' }, 'Reading the player’s USB details…'));
  const card = h('div', { class: 'card', id: 'player-status', style: 'padding:14px;display:flex;flex-direction:column;gap:8px' },
    h('span', { class: 'label' }, 'Player status'), body);
  call('DeviceHardware').then(st => {
    body.replaceChildren(
      h('div', { id: 'ps-firmware' }, st.firmwareText),
      h('div', { id: 'ps-battery' }, st.batteryKnown ? h('span', null, h('b', null, st.batteryText)) : st.batteryText),
      st.notes.map(n => h('div', { class: 'note', style: 'margin:0' }, n)),
      h('div', { class: 'note', style: 'margin:0' }, st.unverified + ' Over USB storage mode neither value is a file on the drive.'));
  }).catch(e => body.replaceChildren(h('div', { class: 'note' }, 'Unknown: ' + msg(e))));
  return card;
}
