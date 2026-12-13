'use strict';
// Music, Songs and On the player: the PC library and the player's files in one browser
// (Artist and Album columns, a sortable table, a side panel). On the PC view a
// tick means "send to the player" and is saved as the selection Sync music uses.
// On the player view a tick means "delete from the player", with a confirmation.
// Tens of thousands of rows are fine: only the rows on screen are drawn, and
// sorting and filtering run on plain arrays with keys worked out once.

const LM_ROW = 28;
const lm = {
  mode: 'pc', rows: [], sorted: [], del: new Set(),
  sortKey: '', sortDir: 1, q: '', artist: null, album: null, focus: null, infoSeq: 0,
};

const LM_COLS = [
  ['title', 'Title'], ['artist', 'Artist'], ['album', 'Album'], ['year', 'Year'], ['trackNo', '#'], ['discNo', 'Disc'],
  ['genre', 'Genre'], ['format', 'Format'], ['size', 'Size'], ['flag', 'On player'],
];

// Builds a scrolling list that draws only the rows in view. box scrolls; the
// header (if any) is already inside box and headerH tall.
function lmVList(box, headerH, draw) {
  const spacer = h('div', { style: 'position:relative' });
  box.append(spacer);
  let items = [];
  const paint = () => {
    const top = Math.max(0, box.scrollTop - headerH), hgt = box.clientHeight || 400;
    const a = Math.max(0, Math.floor(top / LM_ROW) - 4), b = Math.min(items.length, Math.ceil((top + hgt) / LM_ROW) + 4);
    const els = [];
    for (let i = a; i < b; i++) { const el = draw(items[i], i); el.style.top = (i * LM_ROW) + 'px'; els.push(el); }
    spacer.replaceChildren(...els);
  };
  let raf = 0;
  box.addEventListener('scroll', () => { if (!raf) raf = requestAnimationFrame(() => { raf = 0; paint(); }); });
  return {
    set(list) { items = list; spacer.style.height = (list.length * LM_ROW) + 'px'; if (box.scrollTop > list.length * LM_ROW) box.scrollTop = 0; paint(); },
    paint,
  };
}

function lmNorm(r, mode) {
  const ba = r.albumArtist || r.artist || '(unknown artist)';
  const bal = r.album || '(unknown album)';
  const id = mode === 'pc' ? r.rel : r.path;
  const flag = mode === 'pc' ? !!r.onPlayer : !!r.ours;
  const row = {
    id, k: id.toLowerCase(), title: r.title || '', artist: r.artist || '', albumArtist: r.albumArtist || '', album: r.album || '', year: r.year || 0,
    trackNo: r.trackNo || 0, discNo: r.discNo || 0, genre: r.genre || '', format: r.format || '', size: r.size || 0, flag, ba, bal,
    bak: ba.toLowerCase(), balk: bal.toLowerCase(),
  };
  row.sk = { title: row.title.toLowerCase(), artist: (row.artist || ba).toLowerCase(), album: bal.toLowerCase(), genre: row.genre.toLowerCase(), format: row.format.toLowerCase() };
  row.s = [row.title, row.artist, row.albumArtist, row.album, row.year || '', row.trackNo || '', row.discNo || '', row.genre, row.format, syncSize(row.size), flag ? 'yes' : 'no', id].join('\u0001').toLowerCase();
  return row;
}

// Default order: artist, year, album, disc, track. A clicked column goes first, then the default order breaks ties.
function lmSort() {
  const num = k => (a, b) => (a[k] - b[k]);
  const str = k => (a, b) => (a.sk[k] < b.sk[k] ? -1 : a.sk[k] > b.sk[k] ? 1 : 0);
  const base = [(a, b) => (a.bak < b.bak ? -1 : a.bak > b.bak ? 1 : 0), num('year'), str('album'), num('discNo'), num('trackNo'), str('title')];
  const first = {
    title: str('title'), artist: str('artist'), album: str('album'), genre: str('genre'), format: str('format'),
    year: num('year'), trackNo: num('trackNo'), discNo: num('discNo'), size: num('size'), flag: (a, b) => (a.flag === b.flag ? 0 : a.flag ? -1 : 1),
  }[lm.sortKey];
  const cmps = first ? [first, ...base] : base;
  const dir = first ? lm.sortDir : 1;
  lm.sorted = lm.rows.slice().sort((a, b) => {
    for (let i = 0; i < cmps.length; i++) { const c = cmps[i](a, b); if (c) return i === 0 && first ? c * dir : c; }
    return 0;
  });
}

const lmTicks = () => (lm.mode === 'pc' ? pc.sel : lm.del);

const viewSongs = (main, live) => viewFiles(main, live, 'pc');
const viewOnPlayer = (main, live) => viewFiles(main, live, 'player');

async function viewFiles(main, live, mode) {
  if (lm.mode !== mode) { lm.mode = mode; lmReset(); }
  pc.onTicks = null;
  const { content } = frame(main, 'Music');
  content.classList.add('fill');
  let data;
  if (mode === 'pc') {
    data = await pcGate(content, live);
    if (!data) return;
    lm.rows = pc.rows;
  } else {
    if (needStorage(content)) return;
    content.append(busy('Reading the player. A big library takes a minute the first time.'));
    try { data = await call('PlayerLibrary', state.root, !!lm.rescan); } catch (e) {
      if (live()) content.replaceChildren(h('div', { class: 'err', role: 'alert' }, msg(e)), h('button', { class: 'btn', type: 'button', onclick: () => showScreen('onplayer') }, 'Try again'));
      return;
    }
    const first = !state.scanned.has(state.root) || lm.rescan;
    state.scanned.add(state.root);
    if (first) dockPlaylists();
    lm.rescan = false;
    if (!live()) return;
    lm.rows = (data || []).map(r => lmNorm(r, 'player'));
    lm.del = new Set();
  }
  lmDraw(content, data, live);
}

function lmReset() { lm.artist = null; lm.album = null; lm.focus = null; lm.q = ''; lm.sortKey = ''; lm.sortDir = 1; }

function lmDraw(content, data, live) {
  const isPc = lm.mode === 'pc';
  lmSort();

  const search = h('input', { type: 'search', id: 'lm-search', placeholder: 'Search every column', 'aria-label': 'Search every column', style: 'width:200px', value: lm.q });
  const count = h('span', { class: 'note', style: 'margin:0', id: 'lm-count', role: 'status' });
  const saved = h('span', { class: 'note', style: 'margin:0', id: 'lm-saved', role: 'status' });
  const allBtn = h('button', { class: 'btn', type: 'button', id: 'lm-all', title: 'Tick every song shown here' }, 'Select all');
  const noneBtn = h('button', { class: 'btn', type: 'button', id: 'lm-none', title: 'Untick every song shown here' }, 'Deselect all');
  const rescan = h('button', { class: 'btn', type: 'button', title: isPc ? 'Look in your music folders for new files' : 'Read the player again', onclick: async () => {
    if (!isPc) { lm.rescan = true; showScreen('onplayer'); return; }
    content.replaceChildren(busy('Reading your music folders again'));
    try { await pcLoad(true); } catch (e) { pcDrop(); }
    if (live()) showScreen('songs');
  } }, 'Read again');
  const studyB = isPc ? null : h('button', { class: 'btn', type: 'button', id: 'lm-study', disabled: true, title: 'Copy the ticked songs to the player’s Language Study folder', onclick: async () => {
    try { syncUI.study = await call('StudyPlan', state.root, lm.rows.filter(r => lm.del.has(r.k)).map(r => r.id)); showScreen('sync'); } catch (e) { alert(msg(e)); }
  } }, 'Language Study');
  const delBtn = isPc ? null : h('button', { class: 'btn pri', type: 'button', id: 'lm-delete', disabled: true }, 'Delete from player…');
  const bar = h('div', { class: 'lm-bar' }, search, allBtn, noneBtn, count, h('span', { class: 'sp' }), saved, rescan, studyB, delBtn);

  const notes = [];
  if (isPc) notes.push(...pcNotes(data));
  if (isPc && data.problems) notes.push(h('div', { class: 'note', style: 'margin:0 0 8px' }, fmt(data.problems) + ' file' + (data.problems === 1 ? ' has' : 's have') + ' no readable tags and ' + (data.problems === 1 ? 'is' : 'are') + ' listed by file name.'));
  if (!isPc) notes.push(h('div', { class: 'note', style: 'margin:0 0 8px' }, 'Every audio file Songbindle finds on this storage, including music that was already there. Tick some to delete them or to send them to Language Study; deleting lists them first and asks.'));

  // Browser: Artist and Album columns.
  const artBox = h('div', { class: 'lm-col', id: 'lm-artists', role: 'listbox', 'aria-label': 'Artists' });
  const albBox = h('div', { class: 'lm-col', id: 'lm-albums', role: 'listbox', 'aria-label': 'Albums' });
  const browser = h('div', { class: 'lm-browser' }, h('div', { class: 'card' }, artBox), h('div', { class: 'card' }, albBox));

  // Table.
  const head = h('div', { class: 'lm-row lm-head', role: 'row' }, h('span', null), LM_COLS.map(([k, label]) => {
    const t = !isPc && k === 'flag' ? 'Songbindle' : label;
    return h('button', { class: 'lm-th', type: 'button', 'data-k': k, onclick: () => { if (lm.sortKey === k) lm.sortDir = -lm.sortDir; else { lm.sortKey = k; lm.sortDir = 1; } lmSort(); refresh(); } }, t, ' ', h('span', { class: 'lm-arrow' }));
  }));
  const tbox = h('div', { class: 'lm-table', id: 'lm-table', role: 'table', 'aria-label': 'Tracks' }, head);
  const side = h('aside', { class: 'card lm-side', id: 'lm-side', 'aria-label': 'Track details' }, h('div', { class: 'empty', style: 'padding:20px' }, 'Click a track to see its picture and details.'));
  side.hidden = true;
  const split = h('div', { class: 'lm-split' }, h('div', { class: 'card lm-tcard' }, tbox), side);
  content.replaceChildren(...notes, bar, browser, split);

  const aList = lmVList(artBox, 0, (g) => lmGroupRow(g, true, refresh));
  const bList = lmVList(albBox, 0, (g) => lmGroupRow(g, false, refresh));
  const tList = lmVList(tbox, 30, (r) => lmTrackRow(r, showInfo));

  function refresh() {
    lmCompute();
    aList.set(lm.artists); bList.set(lm.albums); tList.set(lm.vis);
    head.querySelectorAll('.lm-th').forEach(b => { b.querySelector('.lm-arrow').textContent = b.dataset.k === lm.sortKey ? (lm.sortDir > 0 ? '▲' : '▼') : ''; });
    updateCount();
  }
  lm.refresh = refresh;
  function updateCount() {
    const t = lmTicks();
    let bytes = 0, n = 0;
    for (const r of lm.rows) if (t.has(r.k)) { n++; bytes += r.size; }
    count.textContent = fmt(n) + ' of ' + fmt(lm.rows.length) + ' ticked, ' + syncSize(bytes) + (lm.vis.length === lm.rows.length ? '' : ', ' + fmt(lm.vis.length) + ' shown');
    if (studyB) studyB.disabled = n === 0;
    if (delBtn) { delBtn.disabled = n === 0; delBtn.textContent = n ? 'Delete ' + fmt(n) + ' from player…' : 'Delete from player…'; }
  }
  lm.updateCount = updateCount;

  async function showInfo(r) {
    lm.focus = r.k;
    tList.paint();
    const my = ++lm.infoSeq;
    side.hidden = false;
    side.replaceChildren(busy('Reading the file'));
    let ti;
    try { ti = isPc ? await call('PcTrackInfo', r.id) : await call('PlayerTrackInfo', state.root, r.id); }
    catch (e) { if (my === lm.infoSeq) side.replaceChildren(h('div', { class: 'err', role: 'alert' }, msg(e))); return; }
    if (my !== lm.infoSeq || !live()) return;
    lmSide(side, ti);
  }

  allBtn.addEventListener('click', () => { const t = lmTicks(); lm.vis.forEach(r => t.add(r.k)); refresh(); if (isPc) pcChanged(); });
  noneBtn.addEventListener('click', () => { const t = lmTicks(); lm.vis.forEach(r => t.delete(r.k)); refresh(); if (isPc) pcChanged(); });
  let timer = 0;
  search.addEventListener('input', () => { clearTimeout(timer); timer = setTimeout(() => { lm.q = search.value; refresh(); }, 150); });
  if (delBtn) delBtn.addEventListener('click', () => lmConfirmDelete(live));
  refresh();
}

// Works out the Artist and Album columns and the visible tracks from the search and the picks.
function lmCompute() {
  const terms = lm.q.trim().toLowerCase().split(/\s+/).filter(Boolean);
  const base = terms.length ? lm.sorted.filter(r => terms.every(t => r.s.includes(t))) : lm.sorted;
  const t = lmTicks();
  const group = (rows, keyOf, nameOf) => {
    const m = new Map();
    for (const r of rows) {
      const k = keyOf(r);
      let g = m.get(k);
      if (!g) { g = { key: k, name: nameOf(r), rows: [], on: 0 }; m.set(k, g); }
      g.rows.push(r);
      if (t.has(r.k)) g.on++;
    }
    return [...m.values()].sort((a, b) => (a.key < b.key ? -1 : a.key > b.key ? 1 : 0));
  };
  const artists = group(base, r => r.bak, r => r.ba);
  if (lm.artist != null && !artists.some(g => g.key === lm.artist)) lm.artist = null;
  const inArtist = lm.artist == null ? base : base.filter(r => r.bak === lm.artist);
  const albums = group(inArtist, r => r.balk, r => r.bal);
  if (lm.album != null && !albums.some(g => g.key === lm.album)) lm.album = null;
  lm.vis = lm.album == null ? inArtist : inArtist.filter(r => r.balk === lm.album);
  const allOn = rows => rows.reduce((n, r) => n + (t.has(r.k) ? 1 : 0), 0);
  lm.artists = [{ key: null, name: 'All (' + fmt(artists.length) + ' artists)', rows: base, on: allOn(base), all: true }, ...artists];
  lm.albums = [{ key: null, name: 'All (' + fmt(albums.length) + ' albums)', rows: inArtist, on: allOn(inArtist), all: true }, ...albums];
}

function lmGroupRow(g, isArtist, refresh) {
  const t = lmTicks();
  const sel = (isArtist ? lm.artist : lm.album) === g.key;
  const box = h('input', { type: 'checkbox', 'aria-label': (lm.mode === 'pc' ? 'Send ' : 'Delete ') + g.name, checked: g.on > 0 && g.on === g.rows.length, onclick: e => e.stopPropagation(),
    onchange: e => { const on = e.target.checked; g.rows.forEach(r => (on ? t.add(r.k) : t.delete(r.k))); lm.refresh(); if (lm.mode === 'pc') pcChanged(); } });
  box.indeterminate = g.on > 0 && g.on < g.rows.length;
  const row = h('div', { class: 'lm-g' + (sel ? ' on' : ''), role: 'option', 'aria-selected': String(sel), tabindex: '0',
    onclick: () => { if (isArtist) { lm.artist = g.key; lm.album = null; } else lm.album = g.key; lm.refresh(); } },
    box, h('span', { class: 'grow', title: g.name }, g.name), h('span', { class: 'tw' }, fmt(g.rows.length)));
  row.addEventListener('keydown', e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); row.click(); } });
  return row;
}

function lmTrackRow(r, showInfo) {
  const t = lmTicks();
  const box = h('input', { type: 'checkbox', 'aria-label': (lm.mode === 'pc' ? 'Send ' : 'Delete ') + (r.title || r.id), checked: t.has(r.k), onclick: e => e.stopPropagation(),
    onchange: e => { if (e.target.checked) t.add(r.k); else t.delete(r.k); lm.refresh(); if (lm.mode === 'pc') pcChanged(); } });
  const flag = lm.mode === 'pc' ? (r.flag ? 'yes' : 'no') : (r.flag ? 'yes' : 'other');
  const cell = (v, cls) => h('span', { class: cls || '', title: typeof v === 'string' ? v : null }, v);
  const el = h('div', { class: 'lm-row' + (lm.focus === r.k ? ' on' : ''), role: 'row', title: r.id, onclick: () => showInfo(r) },
    box, lm.mode === 'pc' ? cell(r.title || r.id) : h('span', { title: r.title }, Preview.button({ path: r.id, title: r.title, artist: r.artist }, lm.vis.map(v => ({ path: v.id, title: v.title, artist: v.artist })), lm.vis.indexOf(r), 'On the player'), r.title || r.id), cell(r.artist), cell(r.album), cell(r.year || '', 'num'), cell(r.trackNo || '', 'num'), cell(r.discNo || '', 'num'), cell(r.genre),
    cell((r.format || '').toUpperCase()), cell(syncSize(r.size), 'num'), h('span', { class: 'pill ' + (r.flag ? '' : 'mute') }, flag));
  return el;
}

function lmSide(side, ti) {
  const art = ti.art ? h('img', { class: 'lm-art', alt: 'Album art (' + ti.artSource + ')', src: ti.art }) : h('div', { class: 'lm-art lm-noart', role: 'img', 'aria-label': 'No picture' }, 'No picture');
  const kv = rows => h('div', { class: 'kv', style: 'margin-top:6px' }, rows.filter(x => x[1] !== '' && x[1] != null && x[1] !== 0).flatMap(([k, v]) => [h('span', null, k), h('span', { style: 'overflow-wrap:anywhere' }, String(v))]));
  const mod = ti.modified ? new Date(ti.modified).toLocaleString() : '';
  side.replaceChildren(h('button', { class: 'x lm-close', type: 'button', 'aria-label': 'Close the details', onclick: () => { side.hidden = true; lm.focus = null; lm.refresh(); } }, '×'), art,
    h('div', { class: 'lm-sec' }, h('span', { class: 'label' }, 'Track'), kv([['Title', ti.title], ['Artist', ti.artist], ['Album artist', ti.albumArtist], ['Album', ti.album], ['Year', ti.year],
      ['Track', ti.trackNo], ['Disc', ti.discNo], ['Genre', ti.genre]])),
    h('div', { class: 'lm-sec' }, h('span', { class: 'label' }, 'File'), kv([['Path', ti.path], ['Format', (ti.format || '').toUpperCase()], ['Size', syncSize(ti.size)], ['Modified', mod], ['Picture', ti.art ? ti.artSource : '']])));
}

// Delete from player: show exactly what goes, then do it, then show what happened.
async function lmConfirmDelete(live) {
  const paths = lm.rows.filter(r => lm.del.has(r.k)).map(r => r.id);
  if (!paths.length) return;
  let pv;
  try { pv = await call('DeletePreview', state.root, paths); } catch (e) { alert(msg(e)); return; }
  const close = () => { ov.remove(); document.removeEventListener('keydown', onKey); };
  const onKey = e => { if (e.key === 'Escape') close(); };
  const body = h('div', { class: 'ob-body' });
  const go = h('button', { class: 'btn pri', type: 'button', id: 'lm-confirm' }, 'Delete ' + fmt(pv.files.length) + ' file' + (pv.files.length === 1 ? '' : 's') + ' (' + syncSize(pv.bytes) + ')');
  const cancel = h('button', { class: 'btn', type: 'button', id: 'lm-cancel', onclick: close }, 'Cancel');
  const ov = h('div', { class: 'ob-ov', role: 'dialog', 'aria-modal': 'true', 'aria-label': 'Delete from the player' },
    h('div', { class: 'ob' }, h('h2', null, 'Delete from the player?'), body, h('div', { class: 'ob-foot' }, h('span', { class: 'sp' }), cancel, go)));
  body.append(
    h('div', null, h('b', null, fmt(pv.files.length) + ' file' + (pv.files.length === 1 ? '' : 's') + ', ' + syncSize(pv.bytes)), ' will be deleted from ', h('span', { class: 'mono' }, state.root), '. This cannot be undone.'),
    pv.foreign ? h('div', { class: 'warnbox', role: 'alert' }, h('span', { class: 'led warn', style: 'margin-top:6px' }), h('div', null, fmt(pv.foreign) + ' of them were not copied by Songbindle (music that was already on the player or copied by hand). They are deleted too.')) : null,
    h('div', { class: 'card', style: 'max-height:240px;overflow:auto' }, pv.files.map(f => h('div', { class: 'dl' }, h('span', { class: 'nm mono', title: f.path }, f.path), h('span', { class: 'sp' }),
      f.ours ? null : h('span', { class: 'pill mute' }, 'other'), h('span', { class: 'num' }, syncSize(f.size))))),
    pv.untick ? h('div', { class: 'note', style: 'margin:0' }, fmt(pv.untick) + ' of them ' + (pv.untick === 1 ? 'is' : 'are') + ' ticked in the PC library selection. They will be unticked there so the next sync does not send them back.') : null,
    pv.playlists.length ? h('div', { class: 'note', style: 'margin:0' }, 'These playlists list some of the files and will have missing entries (they are not changed): ' + pv.playlists.join(', ') + '.') : null,
    h('div', { class: 'note', style: 'margin:0' }, 'Folders left empty inside the music folder are removed too. Your PC files are never touched.'));
  document.addEventListener('keydown', onKey);
  document.body.append(ov);
  cancel.focus();
  go.addEventListener('click', async () => {
    go.disabled = cancel.disabled = true;
    go.textContent = 'Deleting…';
    let res, err = '';
    try { res = await call('DeleteFromPlayer', state.root, paths); } catch (e) { err = msg(e); }
    body.replaceChildren(
      err ? h('div', { class: 'err', role: 'alert' }, err) : null,
      res ? h('div', { id: 'lm-result' }, h('b', null, fmt(res.deleted.length) + ' deleted (' + syncSize(res.bytes) + ')'),
        res.removedFolders ? ', ' + fmt(res.removedFolders) + ' empty folder' + (res.removedFolders === 1 ? '' : 's') + ' removed' : '',
        res.unticked ? ', ' + fmt(res.unticked) + ' unticked in the PC selection' : '', '.') : null,
      res && res.failed.length ? h('div', { class: 'err', role: 'alert' }, h('b', null, fmt(res.failed.length) + ' failed'), res.failed.slice(0, 20).map(x => h('div', { class: 'mono', style: 'overflow-wrap:anywhere' }, x))) : null,
      res && res.playlists.length ? h('div', { class: 'note', style: 'margin:0' }, 'Playlists that still list deleted tracks (not changed; they are rebuilt the next time you send): ' + res.playlists.join(', ') + '.') : null);
    go.remove();
    cancel.disabled = false;
    cancel.textContent = 'Close';
    cancel.onclick = () => { close(); if (live()) { lm.rescan = false; showScreen('onplayer'); } };
    pcDrop();
    refreshStorages().then(() => { dockKick(); dockPlaylists(); });
  });
}
