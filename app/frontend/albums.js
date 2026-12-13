'use strict';
// The PC library as the window sees it: one copy of the tracks and the ticks,
// shared by Albums, Artists, Songs and the bundle panel. A tick means "goes to
// the player" and is saved as the selection the sync uses. This file also draws
// the Albums and Artists screens and the cover pictures.

const pc = { data: null, key: null, rows: [], albums: [], sel: new Set(), stale: [], loading: null, loadKey: '', saveTimer: 0, saveText: '', onTicks: null };

function pcDrop() { pc.data = null; pc.key = null; }

// pcLoad reads the library once per storage; later calls get the same copy.
async function pcLoad(rescan) {
  const key = state.root || '';
  if (!rescan && pc.data && pc.key === key) return pc.data;
  if (!rescan && pc.loading && pc.loadKey === key) return pc.loading;
  // pc.loading is set before anything is awaited, so two callers share one job.
  const job = pcFlush().then(() => call('PcLibrary', key, !!rescan)).then(data => {
    if (pc.loading !== job) return pcLoad(false); // a newer read took over: wait for that one
    pc.data = data; pc.key = key;
    pc.rows = data.tracks.map(r => lmNorm(r, 'pc'));
    pc.sel = new Set(data.tracks.filter(t => t.selected).map(t => t.rel.toLowerCase()));
    pc.stale = data.stale || [];
    pc.albums = pcAlbums(pc.rows);
    return data;
  }).finally(() => { if (pc.loading === job) pc.loading = null; });
  pc.loading = job; pc.loadKey = key;
  return job;
}

// Saves the ticks half a second after the last change.
function pcChanged() {
  clearTimeout(pc.saveTimer);
  pcSaved('Saving…');
  pc.saveTimer = setTimeout(pcSave, 500);
  if (pc.onTicks) pc.onTicks();
  dockDraw();
}
function pcSaved(t) {
  pc.saveText = t;
  const el = document.getElementById('lm-saved');
  if (el) el.textContent = t;
}
async function pcSave() {
  clearTimeout(pc.saveTimer); pc.saveTimer = 0;
  const paths = pc.rows.filter(r => pc.sel.has(r.k)).map(r => r.id).concat(pc.stale);
  try { await call('PcSaveSelection', paths); pcSaved('Selection saved'); return true; } catch (e) { pcSaved('Not saved: ' + msg(e)); return false; }
}
// pcFlush saves now when a change is still waiting. False: it could not be saved.
async function pcFlush() { return pc.saveTimer ? pcSave() : true; }

// Tracks become albums by album artist and name. Without an album artist the
// folder decides, so a compilation stays one album.
function pcAlbums(rows) {
  const m = new Map();
  for (const r of rows) {
    const dir = r.k.slice(0, r.k.lastIndexOf('/') + 1);
    const key = r.balk + '|' + (r.albumArtist ? r.albumArtist.toLowerCase() : '/' + dir);
    let a = m.get(key);
    if (!a) { a = { key, name: r.bal, artist: r.ba, year: 0, rows: [] }; m.set(key, a); }
    if (!r.albumArtist && a.artist !== r.ba) a.artist = 'Various artists';
    if (r.year && !a.year) a.year = r.year;
    a.rows.push(r);
  }
  const cmp = (x, y) => (x < y ? -1 : x > y ? 1 : 0);
  const list = [...m.values()];
  for (const a of list) {
    a.rows.sort((x, y) => x.discNo - y.discNo || x.trackNo - y.trackNo || cmp(x.k, y.k));
    a.ak = a.artist.toLowerCase();
    a.s = (a.name + ' ' + a.artist + ' ' + a.year + ' ' + a.rows.map(r => r.title + ' ' + r.artist + ' ' + r.genre).join(' ')).toLowerCase();
  }
  return list.sort((a, b) => cmp(a.ak, b.ak) || a.year - b.year || cmp(a.name.toLowerCase(), b.name.toLowerCase()));
}

// What a set of tracks means for the player: on = ticked, have = there already,
// send = ticked and not there yet.
function pcCount(rows) {
  let on = 0, have = 0, send = 0, bytesN = 0;
  for (const r of rows) {
    const t = pc.sel.has(r.k);
    if (t) on++;
    if (r.flag) have++;
    if (t && !r.flag) { send++; bytesN += r.size; }
  }
  return { n: rows.length, on, have, send, bytes: bytesN };
}
function pcStateText(c) {
  if (c.send) return c.send === c.n ? 'In the bundle' : c.send + ' of ' + c.n + ' in the bundle';
  if (c.have && c.on < c.have) return c.on ? 'On the player, some unticked' : 'On the player, unticked';
  if (c.have) return c.have === c.n ? 'On the player' : c.have + ' of ' + c.n + ' on the player';
  return state.root ? 'Not on the player' : 'Not in the bundle';
}

/* ---------------------------------------------------------------- Covers */

const coverCache = new Map(); // 'pc|path' or 'root|path' -> Promise<data URL>
const coverQueue = { running: 0, list: [] };
function coverNext() {
  while (coverQueue.running < 4 && coverQueue.list.length) {
    const job = coverQueue.list.pop(); // newest first: what is on screen now
    coverQueue.running++;
    job().finally(() => { coverQueue.running--; coverNext(); });
  }
}
function coverURL(where, path) {
  const key = where + '|' + path;
  if (!coverCache.has(key)) {
    coverCache.set(key, new Promise(done => {
      coverQueue.list.push(() => (where === 'pc' ? call('PcCover', path) : call('PlayerCover', where, path)).then(u => done(u || ''), () => done('')));
      coverNext();
    }));
  }
  return coverCache.get(key);
}
const coverSeen = new IntersectionObserver(es => es.forEach(e => {
  if (!e.isIntersecting) return;
  coverSeen.unobserve(e.target);
  const el = e.target;
  coverURL(el.dataset.where, el.dataset.path).then(u => { if (u) el.replaceChildren(h('img', { src: u, alt: '', draggable: 'false' })); });
}), { rootMargin: '200px' });

// cover draws a picture, or a plain tile with the first letter while it
// loads and when there is none. where is 'pc' or a storage root.
function cover(where, path, name, cls) {
  let n = 0;
  for (const ch of String(name || '')) n = (n * 31 + ch.codePointAt(0)) % 997;
  const el = h('span', { class: 'cov c' + (n % 6) + (cls ? ' ' + cls : ''), 'aria-hidden': 'true', 'data-where': where, 'data-path': path }, h('i', null, ([...String(name || '?').trim()][0] || '?').toUpperCase()));
  if (path) coverSeen.observe(el);
  return el;
}

/* ---------------------------------------------------------------- Albums */

const albUI = { q: '', artist: null, open: null, top: 0 };

// pcGate draws "reading…", the missing-folder start and errors. It returns the
// library, or null when there is nothing to show.
async function pcGate(content, live) {
  if (!state.ready) { content.replaceChildren(busy('Looking for your player and your music')); return null; } // boot draws this screen again
  if (state.settings && !(state.settings.libraryFolders || []).length) {
    const err = h('div', { class: 'err', role: 'alert', hidden: true });
    content.replaceChildren(h('div', { class: 'empty start' }, h('h2', null, 'Where is your music?'),
      h('p', null, 'Choose the folder on this computer that holds your music. Songbindle only reads it.'), err,
      h('button', { class: 'btn pri', type: 'button', id: 'al-addlib', onclick: async () => {
        try { state.settings = (await call('AddLibraryFolder')) || state.settings; pcDrop(); showScreen(state.screen); dockKick(); } catch (e) { err.hidden = false; err.textContent = msg(e); }
      } }, 'Choose music folder…')));
    return null;
  }
  if (!pc.data || pc.key !== (state.root || '')) content.replaceChildren(busy('Reading the tags of your music. A big library takes a minute the first time.'));
  try {
    const d = await pcLoad(false);
    return live() ? d : null;
  } catch (e) {
    if (live()) content.replaceChildren(h('div', { class: 'err', role: 'alert' }, msg(e)),
      h('div', { class: 'row' }, h('button', { class: 'btn', type: 'button', onclick: () => showScreen('settings') }, 'Open Settings'),
        h('button', { class: 'btn', type: 'button', onclick: () => showScreen(state.screen) }, 'Try again')));
    return null;
  }
}

function pcNotes(d) {
  const n = [];
  if (d.seeded) n.push(h('div', { class: 'note', id: 'lm-seeded' }, 'First run: the songs already on the player are ticked, so nothing changes there until you change a tick. New music starts unticked.'));
  if (d.noSelection) n.push(h('div', { class: 'note' }, 'No player is connected, so there is no selection to start from. The first change you make saves one.'));
  return n;
}

// The round button on a cover: + adds, a tick takes it out again.
function tickBtn(rows, name, after) {
  const b = h('button', { class: 'tick', type: 'button', onclick: e => {
    e.stopPropagation();
    const c = pcCount(rows), add = c.on < c.n;
    rows.forEach(r => (add ? pc.sel.add(r.k) : pc.sel.delete(r.k)));
    pcChanged(); after();
  } });
  b.sync = () => {
    const c = pcCount(rows);
    b.className = 'tick' + (c.send ? ' send' : c.on && c.have ? ' have' : '') + (c.on && c.on < c.n ? ' part' : '');
    b.replaceChildren(icon(c.on ? (c.on < c.n ? 'dash' : 'tick') : 'plus', 18));
    b.setAttribute('aria-pressed', String(c.on === c.n));
    b.setAttribute('aria-label', (c.on < c.n ? 'Add ' : 'Take out ') + name);
    b.title = c.on < c.n ? 'Add to the bundle' : 'Take out of the bundle';
  };
  b.sync();
  return b;
}

// pcBar is the row above the covers: search, Select all and Deselect all (both
// act on what the search shows), how much is ticked, and whether it is saved.
function pcBar(find, shown, after) {
  const put = on => { shown().forEach(r => (on ? pc.sel.add(r.k) : pc.sel.delete(r.k))); pcChanged(); after(); };
  const all = h('button', { class: 'btn', type: 'button', id: 'pc-all', title: 'Tick everything shown here', onclick: () => put(true) }, 'Select all');
  const none = h('button', { class: 'btn', type: 'button', id: 'pc-none', title: 'Untick everything shown here', onclick: () => put(false) }, 'Deselect all');
  const count = h('span', { class: 'note', id: 'pc-count', role: 'status' });
  const bar = h('div', { class: 'lm-bar' }, find, all, none, count, h('span', { class: 'sp' }), h('span', { class: 'note', id: 'lm-saved', role: 'status' }));
  bar.sync = () => {
    const rows = shown(), c = pcCount(rows), t = rows.length === pc.rows.length ? c : pcCount(pc.rows);
    count.textContent = fmt(t.on) + ' of ' + songs(t.n) + ' ticked' + (rows.length === pc.rows.length ? '' : ', ' + fmt(rows.length) + ' shown');
    all.disabled = c.on === c.n; none.disabled = !c.on;
  };
  pc.onTicks = bar.sync;
  return bar;
}

async function viewAlbums(main, live) {
  const search = h('input', { type: 'search', id: 'al-search', placeholder: 'Artist, album or song', 'aria-label': 'Find music', value: albUI.q });
  const { content } = frame(main, 'Music');
  content.classList.add('fill', 'albums');
  const d = await pcGate(content, live);
  if (!d) return;
  let shown = [];
  const bar = pcBar(h('label', { class: 'find' }, icon('find', 18), search), () => shown, () => { cards.forEach(el => el.sync()); const a = pc.albums.find(x => x.key === albUI.open); if (a) drawSheet(a); });
  const chip = h('div', { class: 'row', hidden: albUI.artist == null });
  if (albUI.artist != null) chip.append(h('button', { class: 'btn', type: 'button', id: 'al-allartists', onclick: () => { albUI.artist = null; albUI.top = 0; showScreen('albums'); } }, 'Show every artist'), h('b', null, (pc.albums.find(a => a.ak === albUI.artist) || {}).artist || ''));
  const grid = h('div', { class: 'grid', id: 'al-grid' });
  const scroll = h('div', { class: 'gridbox' }, ...pcNotes(d), chip, grid);
  const sheet = h('section', { class: 'sheet', id: 'al-sheet', hidden: true });
  content.replaceChildren(bar, scroll, sheet);

  const cards = new Map();
  function card(a) {
    if (cards.has(a.key)) return cards.get(a.key);
    const st = h('span', { class: 'st' });
    const tick = tickBtn(a.rows, a.name, () => { el.sync(); if (albUI.open === a.key) drawSheet(a); });
    const open = h('button', { class: 'alb-open', type: 'button', title: a.name + ', ' + a.artist, onclick: () => { albUI.open = albUI.open === a.key ? null : a.key; mark(); } },
      cover('pc', a.rows[0].id, a.name), h('b', null, a.name), h('span', null, a.artist), st);
    const el = h('article', { class: 'alb' }, open, tick);
    el.sync = () => { const c = pcCount(a.rows); st.textContent = pcStateText(c); el.classList.toggle('in', c.send > 0); tick.sync(); };
    el.mark = on => { el.classList.toggle('on', on); open.setAttribute('aria-expanded', String(on)); };
    el.sync();
    cards.set(a.key, el);
    return el;
  }
  function mark() {
    cards.forEach((el, k) => el.mark(k === albUI.open));
    const a = pc.albums.find(x => x.key === albUI.open);
    if (a) drawSheet(a); else { sheet.hidden = true; sheet.replaceChildren(); }
    if (a && cards.has(a.key)) cards.get(a.key).scrollIntoView({ block: 'nearest' });
  }

  function drawSheet(a) {
    const c = pcCount(a.rows);
    const fmts = [...new Set(a.rows.map(r => r.format.toUpperCase()).filter(Boolean))].join(', ');
    const all = h('button', { class: 'btn line', type: 'button', id: 'al-all', onclick: () => { const add = c.on < c.n; a.rows.forEach(r => (add ? pc.sel.add(r.k) : pc.sel.delete(r.k))); pcChanged(); drawSheet(a); cards.get(a.key).sync(); } }, c.on < c.n ? 'Add album to bundle' : c.send ? 'Take out of bundle' : 'Untick album');
    sheet.hidden = false;
    sheet.setAttribute('aria-label', a.name);
    sheet.replaceChildren(
      h('div', { class: 'sheet-h' }, h('div', { class: 'grow' }, h('h2', null, a.name), h('span', null, [a.artist, a.year || '', fmts].filter(Boolean).join(', '))), all,
        h('button', { class: 'x', type: 'button', 'aria-label': 'Close the song list', onclick: () => { albUI.open = null; mark(); } }, '×')),
      h('div', { class: 'songs' }, a.rows.map(r => h('label', { class: 'song', title: r.id },
        h('input', { type: 'checkbox', checked: pc.sel.has(r.k), onchange: e => { e.target.checked ? pc.sel.add(r.k) : pc.sel.delete(r.k); pcChanged(); drawSheet(a); cards.get(a.key).sync(); const again = [...sheet.querySelectorAll('.song input')][a.rows.indexOf(r)]; if (again) again.focus(); } }),
        h('span', { class: 'no' }, r.trackNo || ''), h('span', { class: 'grow' }, r.title || r.id), r.flag ? h('span', { class: 'there' }, 'On the player') : null))));
  }

  function draw() {
    const terms = albUI.q.trim().toLowerCase().split(' ').filter(Boolean);
    const list = pc.albums.filter(a => (albUI.artist == null || a.ak === albUI.artist) && terms.every(t => a.s.includes(t)));
    shown = list.flatMap(a => a.rows); bar.sync();
    grid.replaceChildren(...list.map(card));
    if (!list.length) grid.append(h('div', { class: 'empty' }, pc.albums.length ? 'Nothing matches “' + albUI.q + '”.' : 'No music was found in your folders. Add one in Settings.'));
    if (albUI.open && !list.some(a => a.key === albUI.open)) albUI.open = null;
    mark();
  }
  let timer = 0;
  search.addEventListener('input', () => { clearTimeout(timer); timer = setTimeout(() => { albUI.q = search.value; scroll.scrollTop = 0; draw(); }, 150); });
  draw();
  scroll.scrollTop = albUI.top;
  scroll.addEventListener('scroll', () => { albUI.top = scroll.scrollTop; });
}

/* --------------------------------------------------------------- Artists */

async function viewArtists(main, live) {
  const search = h('input', { type: 'search', id: 'ar-search', placeholder: 'Artist', 'aria-label': 'Find an artist' });
  const { content } = frame(main, 'Music');
  content.classList.add('fill', 'albums');
  const d = await pcGate(content, live);
  if (!d) return;
  let shown = [], cards = [];
  const bar = pcBar(h('label', { class: 'find' }, icon('find', 18), search), () => shown, () => cards.forEach(el => el.sync()));
  const m = new Map();
  for (const a of pc.albums) {
    let g = m.get(a.ak);
    if (!g) { g = { key: a.ak, name: a.artist, albums: [], rows: [] }; m.set(a.ak, g); }
    g.albums.push(a); g.rows.push(...a.rows);
  }
  const grid = h('div', { class: 'grid', id: 'ar-grid' });
  const draw = () => {
    const q = search.value.trim().toLowerCase();
    const list = [...m.values()].filter(g => g.key.includes(q));
    shown = list.flatMap(g => g.rows); bar.sync();
    cards = list.map(g => {
      const st = h('span', { class: 'st' });
      const tick = tickBtn(g.rows, g.name, () => el.sync());
      const el = h('article', { class: 'alb artist' }, h('button', { class: 'alb-open', type: 'button', onclick: () => { albUI.artist = g.key; albUI.q = ''; albUI.open = null; albUI.top = 0; showScreen('albums'); } },
        cover('pc', g.albums[0].rows[0].id, g.name), h('b', null, g.name), h('span', null, g.albums.length + (g.albums.length === 1 ? ' album, ' : ' albums, ') + fmt(g.rows.length) + (g.rows.length === 1 ? ' song' : ' songs')), st), tick);
      el.sync = () => { st.textContent = pcStateText(pcCount(g.rows)); tick.sync(); };
      el.sync();
      return el;
    });
    grid.replaceChildren(...cards);
    if (!grid.firstChild) grid.append(h('div', { class: 'empty' }, 'No artist matches.'));
  };
  search.addEventListener('input', draw);
  content.replaceChildren(bar, h('div', { class: 'gridbox' }, ...pcNotes(d), grid));
  draw();
}
