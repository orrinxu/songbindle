'use strict';
// A playlist made by hand, drawn inside the Playlists screen: the songs, and on
// demand the player's library beside them. Drag tracks, albums or artists across
// to add; drag rows to reorder. Every change
// is saved by the Go side at once (internal/manual enforces the 999 limit and
// the one-storage rule); this file only draws what comes back.

let dragPayload = null; // {paths:[...]} from the library, or {move:index} inside the playlist

function dragSet(e, payload) {
  dragPayload = payload;
  e.dataTransfer.effectAllowed = 'copyMove';
  try { e.dataTransfer.setData('text/plain', 'songbindle'); } catch (x) { /* some engines refuse */ }
}

// Library tree with an add button and a drag handle on every artist, album and track.
function libRow(depth, label, meta, paths, extra) {
  const row = h('div', { class: 'trow', draggable: 'true', 'data-paths': String(paths.length) });
  row.addEventListener('dragstart', e => dragSet(e, { paths }));
  row.addEventListener('dragend', () => { dragPayload = null; });
  return row;
}

function libArtist(a, open, add) {
  const body = h('div', { hidden: !open });
  const arrow = h('span', { class: 'tw' }, open ? '▾' : '▸');
  let built = false;
  const build = () => { if (!built) { built = true; body.append(...a.albums.map(al => libAlbum(al, add))); } };
  if (open) build();
  const all = a.albums.flatMap(al => al.tracks.map(t => t.path));
  const row = libRow(0, a.name, '', all);
  row.append(
    h('button', { class: 't grow-btn', type: 'button', 'aria-expanded': String(!!open), onclick: () => {
      const show = body.hidden; if (show) build();
      body.hidden = !show; arrow.textContent = show ? '▾' : '▸';
    } }, arrow, h('b', { class: 'grow' }, a.name), h('span', { class: 'tw' }, a.trackCount + (a.trackCount === 1 ? ' song' : ' songs'))),
    h('button', { class: 'add', type: 'button', title: 'Add every track by ' + a.name, 'aria-label': 'Add every track by ' + a.name, onclick: () => add(all) }, '+'));
  return h('div', null, row, body);
}

function libAlbum(al, add) {
  const body = h('div', { hidden: true });
  const arrow = h('span', { class: 'tw' }, '▸');
  let built = false;
  const paths = al.tracks.map(t => t.path);
  const row = libRow(1, al.name, '', paths);
  row.classList.add('l1');
  row.append(
    h('button', { class: 't grow-btn', type: 'button', onclick: () => {
      if (!built) {
        built = true;
        body.append(...al.tracks.map((t, i) => {
          const r = libRow(2, t.title, '', [t.path]);
          r.classList.add('l2');
          r.title = t.path;
          r.append(Preview.button(t, al.tracks, i, al.name), h('span', { class: 'tw num', style: 'width:24px' }, t.trackNo || ''), h('span', { class: 'grow' }, t.title),
            h('span', { class: 'tw' }, (t.format || '').toUpperCase()),
            h('button', { class: 'add', type: 'button', 'aria-label': 'Add ' + t.title, onclick: () => add([t.path]) }, '+'));
          return r;
        }));
      }
      const show = body.hidden; body.hidden = !show; arrow.textContent = show ? '▾' : '▸';
    } }, arrow, h('span', { class: 'grow' }, al.name), h('span', { class: 'tw' }, (al.year || '') + ' · ' + al.tracks.length)),
    h('button', { class: 'add', type: 'button', title: 'Add the album ' + al.name, 'aria-label': 'Add the album ' + al.name, onclick: () => add(paths) }, '+'));
  return h('div', null, row, body);
}

// manualPanel draws the playlist state.manualId into host. hooks.changed runs
// after every saved change, hooks.gone after a delete.
async function manualPanel(host, live, hooks) {
  const my = state.manualId;
  let view = await call('ManualGet', state.root, my);
  const stale = () => !live() || state.manualId !== my || pl.kind !== 'manual';
  if (stale()) return;
  if (!view.entries.length) state.manualAdd = true; // an empty playlist starts with the library open

  const notice = h('div', { class: 'note', role: 'status', id: 'mnotice' });
  const warn = e => { notice.className = 'err'; notice.setAttribute('role', 'alert'); notice.textContent = msg(e); };
  const info = t => { notice.className = 'note'; notice.setAttribute('role', 'status'); notice.textContent = t; };

  const search = h('input', { type: 'search', placeholder: 'Find songs on the player', 'aria-label': 'Search the player’s songs' });
  const tree = h('div', { class: 'tree', id: 'mtree' });
  const left = h('div', { class: 'col m-lib', hidden: !state.manualAdd }, h('label', { class: 'find' }, icon('find', 18), search), tree);
  const right = h('div', { class: 'col m-list' });
  const headBox = h('div', { class: 'col m-head' });
  host.replaceChildren(headBox, h('div', { class: 'm-two' + (state.manualAdd ? ' adding' : '') }, left, right));

  const guard = async fn => { try { return await fn(); } catch (e) { warn(e); return null; } };
  const apply = v => { view = v; };

  async function add(paths, at) {
    const r = await guard(() => call('ManualAdd', state.root, view.id, at == null ? -1 : at, paths));
    if (!r) return;
    apply(r.view);
    info(r.added + (r.added === 1 ? ' song' : ' songs') + ' added' + (r.dup ? ', ' + r.dup + ' already in the playlist' : '') + '. Saved.');
    drawRight(); hooks.changed();
  }

  let built = false;
  async function openLibrary(on) {
    state.manualAdd = on;
    left.hidden = !on;
    left.parentNode.classList.toggle('adding', on);
    if (on && !built) { built = true; await runSearch(); }
    drawRight();
  }

  let timer = 0;
  async function runSearch() {
    const q = search.value.trim();
    const artists = (await call('Library', state.root, q)) || [];
    if (stale()) return;
    tree.replaceChildren(...(artists.length ? artists.map(a => libArtist(a, q && artists.length <= 8, p => add(p))) : [h('div', { class: 'empty' }, q ? 'Nothing matches.' : 'No music found.')]));
  }
  search.addEventListener('input', () => { clearTimeout(timer); timer = setTimeout(runSearch, 200); });

  function drawRight() {
    const studyAll = studyBtn(() => view.entries.filter(e => e.path && !e.missing).map(e => e.path), 'Send this playlist to Language Study');
    const rename = async e => {
      const name = e.target.value.trim();
      if (!name || name === view.name) { e.target.value = view.name; return; }
      const v = await guard(() => call('ManualRename', state.root, view.id, name));
      if (v) { apply(v); info('Renamed. The file on the player is renamed when you send.'); hooks.changed(); } else e.target.value = view.name;
    };
    const nameIn = h('input', { type: 'text', class: 'title-in', id: 'mname', 'aria-label': 'Name of the playlist', value: view.name, onchange: rename, onkeydown: e => { if (e.key === 'Enter') e.target.blur(); } });
    const delBtn = h('button', { class: 'btn line', type: 'button', id: 'mdel', onclick: async () => {
      if (!confirm('Delete the playlist “' + view.name + '”? A copy already written to the player stays there.')) return;
      const ok = await guard(async () => { await call('ManualDelete', view.id); return true; });
      if (ok) { state.manualId = ''; hooks.gone(); }
    } }, 'Delete');
    const addBtn = h('button', { class: state.manualAdd ? 'btn line' : 'btn pri', type: 'button', id: 'madd', 'aria-pressed': String(!!state.manualAdd), onclick: () => openLibrary(!state.manualAdd) }, state.manualAdd ? 'Done adding' : 'Add songs');

    const n = view ? view.count : 0, max = view ? view.max : 999;
    const counter = h('span', { class: n >= max ? 'pill warn' : 'note', id: 'mcount', 'aria-live': 'polite' }, n + ' of ' + max + ' songs');
    const rowsBox = h('div', { class: 'mlist', id: 'mlist' });
    headBox.replaceChildren(h('div', { class: 'row' }, nameIn, delBtn, addBtn),
      h('div', { class: 'row' }, counter, view.origin ? h('span', { class: 'note' }, view.origin === 'import' ? 'A copy of a playlist from the player' : 'Made from a song list') : null, h('span', { class: 'sp' }), playable().length ? studyAll : null, playable().length ? Preview.listButton(() => playable(), view.name) : null));

    if (!view.entries.length) rowsBox.append(h('div', { class: 'empty', id: 'mempty' }, 'Drag songs, albums or artists here, or press + beside them.'));
    view.entries.forEach((e, i) => rowsBox.append(entryRow(e, i)));

    const place = (ev, rowEl) => { // insertion index for a drop on rowEl
      const r = rowEl.getBoundingClientRect();
      return Number(rowEl.dataset.i) + (ev.clientY > r.top + r.height / 2 ? 1 : 0);
    };
    const clearMarks = () => rowsBox.querySelectorAll('.mrow').forEach(r => r.classList.remove('over-top', 'over-bot'));
    rowsBox.addEventListener('dragover', ev => {
      if (!dragPayload || !view) return;
      ev.preventDefault();
      clearMarks();
      const row = ev.target.closest && ev.target.closest('.mrow');
      if (row) { const ins = place(ev, row); row.classList.add(ins > Number(row.dataset.i) ? 'over-bot' : 'over-top'); }
    });
    rowsBox.addEventListener('dragleave', ev => { if (!rowsBox.contains(ev.relatedTarget)) clearMarks(); });
    rowsBox.addEventListener('drop', async ev => {
      ev.preventDefault(); clearMarks();
      const p = dragPayload; dragPayload = null;
      if (!p || !view) return;
      const row = ev.target.closest && ev.target.closest('.mrow');
      const ins = row ? place(ev, row) : view.entries.length;
      if (p.move != null) {
        const to = ins > p.move ? ins - 1 : ins;
        if (to === p.move) return;
        const v = await guard(() => call('ManualMove', state.root, view.id, p.move, to));
        if (v) { apply(v); info('Moved. Saved.'); drawRight(); hooks.changed(); }
      } else if (p.paths) add(p.paths, ins);
    });

    const top = right.querySelector('.mlist') ? right.querySelector('.mlist').scrollTop : 0;
    right.replaceChildren(...[
      rowsBox,
      view && view.unresolved ? h('div', { class: 'warnbox', role: 'status' }, h('span', { class: 'led warn', style: 'margin-top:6px' }),
        h('div', null, h('b', null, view.unresolved + ' line' + (view.unresolved === 1 ? '' : 's') + ' of the original could not be found on this storage.'),
          h('div', { style: 'color:var(--ink2)' }, 'They stay in the list, marked in red, and are not written. Remove them with × when you have looked at them.'))) : null,
      n >= max ? h('div', { class: 'warnbox', role: 'alert' }, h('span', { class: 'led warn', style: 'margin-top:6px' }), h('div', null, 'The player holds ' + max + ' tracks per playlist. Remove some before adding more.')) : null,
      notice].filter(Boolean));
    rowsBox.scrollTop = top;
  }

  // Entries that can be previewed: a file on the drive, not an unmatched line.
  const playable = () => (view ? view.entries.filter(e => e.path && !e.missing) : []);

  function entryRow(e, i) {
    const row = h('div', { class: 'mrow' + (e.missing ? ' lost' : ''), draggable: 'true', 'data-i': String(i) });
    row.addEventListener('dragstart', ev => dragSet(ev, { move: i }));
    row.addEventListener('dragend', () => { dragPayload = null; });
    const act = async (fn, okText) => { const v = await guard(fn); if (v) { apply(v); if (okText) info(okText); drawRight(); hooks.changed(); } };
    row.append(
      h('span', { class: 'g', 'aria-hidden': 'true' }, '⋮⋮'),
      h('span', { class: 'num', style: 'color:var(--ink2);width:30px' }, i + 1),
      e.path === '' || e.missing ? null : Preview.button(e, playable(), playable().indexOf(e), view.name),
      e.path === '' ? h('span', { class: 'tt', title: e.raw }, h('b', null, e.raw), ' ', h('span', { class: 'pill warn' }, 'Not found'))
        : h('span', { class: 'tt', title: e.path }, h('b', null, e.title), ' ', h('span', { style: 'color:var(--ink2)' }, [e.artist, e.album].filter(Boolean).join(', ')), e.missing ? h('span', { class: 'pill warn', style: 'margin-left:6px' }, 'Not on drive') : null),
      h('button', { class: 'x mv', type: 'button', 'aria-label': 'Move ' + (i + 1) + ' up', disabled: i === 0, onclick: () => act(() => call('ManualMove', state.root, view.id, i, i - 1)) }, '↑'),
      h('button', { class: 'x mv', type: 'button', 'aria-label': 'Move ' + (i + 1) + ' down', disabled: i === view.entries.length - 1, onclick: () => act(() => call('ManualMove', state.root, view.id, i, i + 1)) }, '↓'),
      h('button', { class: 'x', type: 'button', 'aria-label': 'Remove ' + (i + 1), onclick: () => act(() => call('ManualRemove', state.root, view.id, i), 'Removed. Saved.') }, '×'));
    return row;
  }

  drawRight();
  if (state.manualAdd) await openLibrary(true);
}

// manualImport lists the player's own playlists; taking one makes a copy.
async function manualImport(host, live, done) {
  await refreshStorages();
  if (!live()) return;
  const err = h('div', { class: 'err', role: 'alert', hidden: true });
  const found = ((current() || {}).playlists || []).filter(p => !p.owned);
  host.replaceChildren(h('h2', null, 'Playlists on the player'), h('p', { class: 'note' }, 'Importing makes a Songbindle copy. The original is never changed.'), err,
    found.length ? h('div', { class: 'col', id: 'mimp', style: 'gap:0' }, found.map(p => h('div', { class: 'dl' },
      h('span', { class: 'nm', title: p.rel }, p.name), h('span', { class: 'note' }, fmt(p.tracks) + ' lines'), h('span', { class: 'sp' }),
      h('button', { class: 'btn line', type: 'button', 'data-rel': p.rel, onclick: async () => {
        try { const r = await call('ManualImport', state.root, p.rel); state.manualAdd = false; done(r.view.id); } catch (e) { err.hidden = false; err.textContent = msg(e); }
      } }, 'Import a copy'))))
      : h('div', { class: 'empty' }, 'Songbindle made every playlist on this storage, or there are none.'));
}
