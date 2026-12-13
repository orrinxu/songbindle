'use strict';
// The bundle: the panel on the right that is always there. It shows the player,
// the room on it, what is ticked to go, and one Send button. Send copies the
// songs and then writes the playlists, through the same plans the "See every
// change" screens show. It never removes anything by itself: a plan that
// removes files, or that does not fit, opens the review instead.

const dock = { run: null, err: '', done: '', pls: null, plsKey: '', seq: 0 };

const ART = {
  pocket: '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 216 140"><path d="M14 74h188v46a14 14 0 0 1-14 14H28a14 14 0 0 1-14-14Z" fill="#fff6e6"/><path d="M26 86h164" stroke="#c8452a" stroke-width="3" stroke-dasharray="7 6" stroke-linecap="round"/></svg>',
  lists: '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 216 140"><rect x="66" y="8" width="84" height="110" rx="7" fill="#13231f"/><g stroke="#fff6e6" stroke-width="4" stroke-linecap="round"><path d="M80 26h.1M92 26h44M80 42h.1M92 42h36M80 58h.1M92 58h44"/></g><path d="M14 74h188v46a14 14 0 0 1-14 14H28a14 14 0 0 1-14-14Z" fill="#fff6e6"/><path d="M26 86h164" stroke="#c8452a" stroke-width="3" stroke-dasharray="7 6" stroke-linecap="round"/></svg>',
  slots: '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 134" fill="none" stroke="#13231f" stroke-width="2" stroke-dasharray="7 6"><rect x="34" y="34" width="76" height="76" rx="7" transform="rotate(-12 72 72)"/><rect x="130" y="34" width="76" height="76" rx="7" transform="rotate(12 168 72)"/><rect x="78" y="22" width="84" height="84" rx="7" fill="#4fc79a"/><path d="M120 50v28M106 64h28" stroke-dasharray="none" stroke-width="3" stroke-linecap="round"/></svg>',
  player: '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 134" fill="none" stroke="#13231f" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"><rect x="50" y="5" width="66" height="112" rx="9"/><rect x="58" y="14" width="50" height="80" rx="3"/><path d="M116 28h3v10h-3M116 46h3v10h-3M116 64h3v8h-3"/><circle cx="83" cy="46" r="14"/><circle cx="83" cy="46" r="3"/><path d="M66 78h34M66 86h18"/><g transform="translate(0 2)"><rect x="126" y="112" width="10" height="11"/><rect x="136" y="108" width="24" height="19" rx="4" fill="#13231f"/><path d="M160 117.5h12c14 0 20-8 20-20V60" stroke-width="5"/></g></svg>',
};
// bundleArt draws the pocket with the covers that are about to go standing in it.
// With no covers it draws the named picture instead: 'lists' when only playlists
// are going, 'slots' when nothing is, 'player' when no player is connected.
function bundleArt(albums, without) {
  const box = h('div', { class: 'pocket', 'aria-hidden': 'true' }, albums.length
    ? h('div', { class: 'peek n' + Math.min(albums.length, 3) }, albums.slice(0, 3).map(a => cover('pc', a.rows[0].id, a.name))) : null);
  box.append(new DOMParser().parseFromString(ART[albums.length ? 'pocket' : without], 'image/svg+xml').documentElement);
  return box;
}

// dockKick reads the library in the background so the panel can count.
function dockKick() {
  dockDraw();
  if (!state.ready || !state.settings || !(state.settings.libraryFolders || []).length) return;
  pcLoad(false).then(dockDraw, dockDraw);
}

// dockPlaylists asks what the next write would do. It only runs once the
// player's tags have been read, because that can take a minute.
async function dockPlaylists() {
  const root = state.root, my = ++dock.seq;
  if (!root || !state.scanned.has(root) || dock.run) return;
  try {
    const p = await call('ReviewPlan', root);
    if (my !== dock.seq || root !== state.root) return;
    dock.pls = p.items.filter(i => i.status === 'new' || i.status === 'updated');
    dock.plsKey = root;
  } catch (e) { dock.pls = null; }
  dockDraw();
}

const songs = n => fmt(n) + (n === 1 ? ' song' : ' songs');
const lists = n => fmt(n) + (n === 1 ? ' playlist' : ' playlists');

function dockDraw() {
  const box = document.getElementById('dock');
  if (!box) return;
  const c = current();
  const sec = sectionOf(state.screen);
  box.hidden = !!sec.noDock;
  if (box.hidden) return;
  const focus = document.activeElement && box.contains(document.activeElement) ? document.activeElement.id : '';

  if (!c) {
    const picked = state.ready && pc.data && pc.key === '' ? pc.albums.filter(a => pcCount(a.rows).send) : [];
    const n = picked.length ? pcCount(pc.rows) : null;
    box.replaceChildren(h('div', { class: 'dk-h' }, h('h2', null, state.ready ? 'No player yet' : 'Looking for your player')), bundleArt(picked, 'player'),
      n ? h('p', null, h('b', null, songs(n.send) + ' in the bundle'), ', ' + syncSize(n.bytes) + '. What is already on the player is skipped.') : null,
      h('p', null, state.ready ? (n ? 'Connect the player' : 'Connect it') + ' over USB and let it open as a drive.' + (n ? '' : ' You can fill the bundle before that.') : 'Reading the drives…'),
      dock.err ? h('p', { class: 'dk-err', role: 'alert' }, dock.err) : null,
      h('span', { class: 'sp' }),
      state.ready ? h('button', { class: 'go', type: 'button', id: 'dk-look', onclick: () => dockFind(false) }, 'Look again') : null,
      state.ready ? h('button', { class: 'lnk', type: 'button', id: 'dk-pick', onclick: () => dockFind(true) }, 'Pick its folder by hand') : null);
    return;
  }

  const ready = pc.data && pc.key === state.root;
  const cnt = ready ? pcCount(pc.rows) : null;
  const going = ready ? pc.albums.map(a => ({ a, c: pcCount(a.rows) })).filter(x => x.c.send) : [];
  const unticked = ready ? cnt.have - (cnt.on - cnt.send) : 0;
  const pls = dock.plsKey === state.root && dock.pls ? dock.pls : [];
  const hasLib = !!(state.settings && (state.settings.libraryFolders || []).length);
  const total = c.totalBytes || 0, free = c.freeBytes || 0, add = cnt ? cnt.bytes : 0;
  const pct = n => (total ? Math.max(0, Math.min(100, 100 * n / total)) : 0);
  const left = free - add;

  const head = h('div', { class: 'dk-h' }, h('h2', null, c.model && c.model.known ? c.model.name.replace(/^Sony /, '') : 'Your player'),
    state.storages.length > 1
      ? h('div', { class: 'dk-st', role: 'group', 'aria-label': 'Storage' }, state.storages.map(s => h('button', { type: 'button', class: s.root === state.root ? 'on' : '', 'aria-pressed': String(s.root === state.root), title: s.root, disabled: !!dock.run, onclick: () => { chooseStorage(s.root); showScreen(state.screen); } }, storageName(s))))
      : h('span', null, storageName(c) + ', connected'));

  const gauge = h('div', { class: 'gauge', role: 'img', 'aria-label': bytes(free) + ' free of ' + bytes(total) }, h('i', { style: 'width:' + pct(total - free) + '%' }), h('i', { class: 'new', style: 'width:' + Math.min(pct(add), pct(free)) + '%' }));
  const room = !total ? null : left < 0
    ? h('p', { class: 'dk-err', id: 'dk-room', role: 'alert' }, h('b', null, syncSize(-left) + ' too much.'), ' Take something out of the bundle.')
    : h('p', { id: 'dk-room' }, h('b', null, bytes(left) + ' free'), ' of ' + bytes(total) + (add ? ' once this is sent' : ''));

  if (dock.run) {
    box.replaceChildren(head, bundleArt(going.map(x => x.a), 'lists'), h('div', { class: 'dk-run', role: 'status' }, h('b', null, dock.run.text), h('div', { class: 'gauge' }, h('i', { style: 'width:' + (dock.run.pct || 0) + '%' })), h('span', { class: 'clip' }, dock.run.sub || '')),
      h('span', { class: 'sp' }),
      dock.run.copying ? h('button', { class: 'go', type: 'button', id: 'dk-cancel', disabled: !!dock.run.cancelled, onclick: () => { dock.run.cancelled = true; call('SyncCancel').catch(() => {}); dockDraw(); } }, dock.run.cancelled ? 'Stopping…' : 'Stop') : null);
    return;
  }

  const rows = going.slice(0, 5).map(x => h('div', { class: 'dk-row' }, cover('pc', x.a.rows[0].id, x.a.name), h('span', null, h('b', null, x.a.name), songs(x.c.send))));
  if (going.length > 5) rows.push(h('div', { class: 'dk-more' }, 'and ' + fmt(going.length - 5) + ' more ' + (going.length === 6 ? 'album' : 'albums')));
  pls.slice(0, 3).forEach(p => rows.push(h('div', { class: 'dk-row' }, h('span', { class: 'dk-ic' }, icon('list', 20)), h('span', null, h('b', null, p.rel.split('/').pop().replace(/[.]m3u8?$/i, '')), 'Playlist, ' + songs(p.tracks)))));
  if (pls.length > 3) rows.push(h('div', { class: 'dk-more' }, 'and ' + lists(pls.length - 3) + ' more'));

  const notes = [];
  if (hasLib && !ready) notes.push(pc.loading ? 'Reading your music…' : 'Your music folders could not be read. See the Music screen.');
  if (unticked > 0) notes.push(songs(unticked) + ' on the player ' + (unticked === 1 ? 'is' : 'are') + ' unticked. ' + (syncOpts().remove ? 'You are asked before anything is removed.' : 'They stay there.'));
  const hasRules = !!(state.edit && state.edit.file.playlists.length);
  if (hasRules && !state.scanned.has(state.root)) notes.push('Playlists are checked when you send.');

  const n = cnt ? cnt.send : 0;
  // Songs edited on the PC are only found by the plan, so the button stays on
  // until a send has just said that the player has everything.
  const canSend = n > 0 || (ready && hasLib && cnt.have > 0 && !dock.done) || pls.length > 0 || (unticked > 0 && syncOpts().remove) || (hasRules && !state.scanned.has(state.root));
  const label = n && pls.length ? 'Send ' + songs(n) + ', ' + lists(pls.length) : n ? 'Send ' + songs(n) + ' to player' : pls.length ? 'Send ' + lists(pls.length) : canSend ? 'Update the player' : 'Nothing to send';

  box.replaceChildren(head, bundleArt(going.map(x => x.a), pls.length ? 'lists' : 'slots'), total ? gauge : null, room,
    rows.length ? h('div', { class: 'dk-list' }, rows) : ready && !dock.done ? h('p', null, 'The bundle is empty. Press + on an album to put it in.') : null,
    dock.done ? h('p', { class: 'dk-done', role: 'status', id: 'dk-done' }, dock.done) : null,
    dock.err ? h('p', { class: 'dk-err', role: 'alert', id: 'dk-error' }, dock.err) : null,
    ...notes.map(t => h('p', { class: 'dk-note' }, t)),
    h('span', { class: 'sp' }),
    (pls.length || hasRules) && !state.styleSet ? h('p', { class: 'dk-note' }, 'Playlist format not checked on this player yet. ', h('button', { class: 'lnk in', type: 'button', onclick: () => showScreen('probe') }, 'Check it')) : null,
    h('button', { class: 'go', type: 'button', id: 'dk-send', disabled: !canSend || left < 0, onclick: dockSend }, label),
    h('button', { class: 'lnk', type: 'button', id: 'dk-review', onclick: () => { syncUI.plan = null; showScreen(n || !pls.length ? 'sync' : 'write'); } }, 'See every change first'));
  if (focus) { const el = document.getElementById(focus); if (el && !el.disabled) el.focus(); }
}

async function dockFind(byHand) {
  dock.err = '';
  try {
    if (byHand) { const s = await call('PickFolder'); if (!s) return; await refreshStorages(); chooseStorage(s.root); } else await refreshStorages();
  } catch (e) { dock.err = msg(e); dockDraw(); return; }
  if (!current() && !byHand) { dock.err = 'Still no drive with a MUSIC folder.'; dockDraw(); return; }
  dockKick();
  showScreen(state.screen);
}

const wait = ms => new Promise(r => setTimeout(r, ms));

async function dockSend() {
  if (dock.run) return;
  const root = state.root;
  const n = pc.data && pc.key === root ? pcCount(pc.rows).send : 0;
  const step = (text, more) => { dock.run = Object.assign({ text }, more); dockDraw(); };
  const review = screen => { dock.run = null; showScreen(screen); };
  dock.err = ''; dock.done = '';
  step('Checking what is new…');
  try {
    if (!await pcFlush()) throw 'Your ticks could not be saved, so nothing was sent.';
    const o = syncOpts(), online = !!(state.settings && state.settings.onlineLookups);
    const sent = [];
    if (state.settings && (state.settings.libraryFolders || []).length) {
      const p = await call('SyncPlan', root, { art: o.art, embed: o.embed, remove: o.remove, rescan: false });
      if (!p.fits || p.remove) { syncUI.plan = null; return review('sync'); }
      if (p.new + p.changed) {
        step('Copying…', { copying: true });
        await call('SyncStartWith', p.id, { lyrics: online && o.lyrics, cover: online && o.cover });
        const st = await dockFollow();
        const r = st.result || {};
        pcDrop();
        if (st.error || r.cancelled || r.noSpace || r.failed) { syncUI.showDone = true; await refreshStorages(); dockKick(); return review('sync'); }
        if (n) sent.push(songs(n));
        if (p.changed) sent.push(fmt(p.changed) + (p.changed === 1 ? ' changed file' : ' changed files'));
      }
    }
    step('Writing the playlists…', { pct: 100, sub: 'The player’s songs are read first' });
    const plan = await call('ReviewPlan', root);
    state.scanned.add(root);
    const w = plan.items.some(i => i.status === 'new' || i.status === 'updated') ? await call('WritePlan', plan.id) : { written: [] };
    if (w.written.length) sent.push(lists(w.written.length));
    dock.done = sent.length ? 'Sent ' + sent.join(' and ') + '. Eject the player so it can rebuild its list of music.' : 'The player already had everything.';
    state.plan = null;
  } catch (e) { dock.err = msg(e); }
  dock.run = null;
  pcDrop();
  try { await refreshStorages(); } catch (e) { /* the next look says so */ }
  dockKick();
  dockPlaylists();
  showScreen(state.screen);
}

// dockFollow shows the copy while it runs and returns its last status.
async function dockFollow() {
  for (;;) {
    const s = await call('SyncStatus');
    const p = s.progress || {}, ex = s.extras || {};
    if (s.phase === 'done' || s.phase === 'idle') return s;
    const cancelled = dock.run && dock.run.cancelled;
    if (s.phase === 'lyrics' || s.phase === 'art') dock.run = { text: s.phase === 'art' ? 'Fetching covers…' : 'Fetching lyrics…', pct: ex.total ? 100 * ex.done / ex.total : 0, sub: ex.current || '', copying: true, cancelled };
    else if (s.phase === 'rescan') dock.run = { text: 'Reading the player again…', pct: 100 };
    else dock.run = { text: 'Copying ' + fmt(p.filesDone || 0) + ' of ' + fmt(p.filesTotal || 0) + ' files', pct: p.bytesTotal ? 100 * p.bytesDone / p.bytesTotal : 0, sub: p.file ? p.file.split('/').pop() : '', copying: true, cancelled };
    dockDraw();
    await wait(400);
  }
}
