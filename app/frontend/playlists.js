'use strict';
// Playlists: every playlist in one list on the left (by rule and by hand), the
// chosen one on the right. A rule is written as a sentence. The hand-made ones
// are drawn by manual.js; lists built from pasted songs are made in taste.js and
// then live here as hand-made ones.

// Each playlist has a tick: only the ticked ones are written to the player. An
// unticked one stays here, and a copy already on the player is left alone.

const pl = { kind: '', idx: -1, info: {}, infoRoot: '', saving: Promise.resolve() };
const setOff = (r, off) => { if (off) r.off = true; else delete r.off; return r; };

const FIELD_LABEL = { albumartist: 'album artist', path: 'folder or file' };
const OP_LABEL = { is: 'is', is_not: 'is not', contains: 'contains', not_contains: 'does not contain', within_days: 'in the last' };
const opLabel = (field, op) => (field === 'year' ? { is: 'is', gte: 'is from', lte: 'is up to' }[op] : null) || OP_LABEL[op] || op;
const SORTS = [['album', 'Album by album'], ['path', 'By folder'], ['added', 'Newest on the player first'], ['year', 'Oldest first'], ['shuffle', 'Shuffled']];

function blankRule(file) {
  let n = 1, name;
  do { name = 'New playlist' + (n > 1 ? ' ' + n : ''); n++; } while (file.playlists.some(p => p.name === name));
  return { name, match: 'all', conditions: [], sort: 'album' };
}

// normalize turns the form's rule into the file format (see examples/rules.json).
function normalize(r) {
  const out = { name: r.name.trim(), conditions: r.conditions.map(c => ({ field: c.field, op: c.op, value: String(c.value) })) };
  if (r.match === 'any') out.match = 'any';
  if (r.sort && r.sort !== 'album') out.sort = r.sort;
  if (r.limit > 0) out.limit = r.limit;
  return out;
}

// mosaic shows up to four covers of a playlist's albums.
function mosaic(tracks) {
  const seen = new Map();
  for (const t of tracks) { const k = t.path.slice(0, t.path.lastIndexOf('/')); if (!seen.has(k)) seen.set(k, t); if (seen.size === 4) break; }
  const a = [...seen.values()];
  if (!a.length) return h('span', { class: 'mos none' }, icon('list', 20));
  const pick = a.length === 4 ? a : a.length === 1 ? a : [a[0], a[1], a[a.length - 1], a[0]];
  return h('span', { class: 'mos n' + pick.length }, pick.map(t => cover(state.root, t.path, t.album || t.title)));
}

async function viewPlaylists(main, live) {
  if (!fieldSpecs) fieldSpecs = await call('Fields');
  if (!state.edit) await refreshStorages();
  if (!live()) return;
  const ed = state.edit;
  const { content } = frame(main, 'Playlists',
    h('button', { class: 'btn line', type: 'button', id: 'pl-taste', onclick: () => showScreen('taste') }, 'Paste a song list'),
    h('button', { class: 'btn pri', type: 'button', id: 'pl-new', onclick: () => choose('new') }, 'New playlist'));
  content.classList.add('fill');
  const listBox = h('div', { class: 'pl-list', id: 'pl-list' });
  const panel = h('section', { class: 'pl-panel', id: 'pl-panel' });
  content.replaceChildren(h('div', { class: 'pl-two' }, listBox, panel));

  const hasDrive = !!current();
  let manual = [];
  if (pl.infoRoot !== state.root) { pl.info = {}; pl.infoRoot = state.root; }
  const dirty = () => JSON.stringify(ed.file) !== ed.saved;

  function choose(kind, id) {
    pl.kind = kind;
    if (kind === 'smart') pl.idx = ed.idx = id;
    if (kind === 'manual') state.manualId = id;
    drawList(); drawPanel();
  }

  function item(key, name, sub, on, off, fn) {
    const inf = pl.info[key];
    const tick = h('input', { type: 'checkbox', checked: !off, 'data-k': key, 'aria-label': 'Send ' + (name || 'this playlist') + ' to the player', title: 'Send this playlist to the player', onchange: e => tickLists([key], e.target.checked) });
    return h('div', { class: 'pl-row' + (off ? ' off' : '') }, tick, h('button', { class: 'pl-item' + (on ? ' on' : ''), type: 'button', 'aria-current': on ? 'true' : null, onclick: fn },
      mosaic(inf ? inf.tracks : []), h('span', null, h('b', null, name || '(no name)'), h('small', null, (inf ? songs(inf.n) + (inf.over ? ', too many' : '') : '') + (sub ? (inf ? ', ' : '') + sub : '')))));
  }
  const smartItem = i => item('s' + i, ed.file.playlists[i].name, '', pl.kind === 'smart' && pl.idx === i, !!ed.file.playlists[i].off, () => choose('smart', i));
  const manualItem = m => item('m' + m.id, m.name, 'by hand', pl.kind === 'manual' && state.manualId === m.id, !!m.off, () => choose('manual', m.id));
  const offNow = () => new Map([...ed.file.playlists.map((r, i) => ['s' + i, !!r.off]), ...manual.map(m => ['m' + m.id, !!m.off])]);

  // tickLists changes only the ticks: a rule with unsaved edits keeps them
  // unsaved. Saves run one after the other; a failed one puts its ticks back.
  function tickLists(keys, on) {
    const was = offNow(), file = JSON.parse(ed.saved);
    const put = offOf => {
      ed.file.playlists.forEach((r, i) => { const k = 's' + i; if (keys.includes(k)) { setOff(r, offOf(k)); if (file.playlists[i]) setOff(file.playlists[i], offOf(k)); } });
      manual.forEach(m => { const k = 'm' + m.id; if (keys.includes(k)) m.off = offOf(k); });
      ed.saved = JSON.stringify(file);
      const at = listBox.contains(document.activeElement) ? document.activeElement : null, again = at && (at.id ? '#' + at.id : at.dataset.k ? '[data-k="' + at.dataset.k + '"]' : '');
      drawList();
      if (again) { const el = listBox.querySelector(again); if (el) (el.disabled ? listBox.querySelector('.pl-all .btn:not(:disabled)') : el).focus(); }
    };
    put(() => !on);
    const rules = keys.some(k => k[0] === 's' && file.playlists[k.slice(1)]) ? JSON.parse(ed.saved) : null;
    const ids = keys.filter(k => k[0] === 'm').map(k => k.slice(1));
    pl.saving = pl.saving.then(async () => {
      if (rules) await call('SaveRules', rules);
      if (ids.length) await call('ManualTick', ids, on);
      dock.done = ''; dockPlaylists();
    }).catch(e => { put(k => was.get(k)); alert(msg(e)); });
  }

  function drawList() {
    const offs = [...offNow()], n = offs.filter(x => !x[1]).length;
    listBox.replaceChildren(
      offs.length ? h('div', { class: 'pl-all' },
        h('button', { class: 'btn', type: 'button', id: 'pl-allon', disabled: n === offs.length, onclick: () => tickLists(offs.map(x => x[0]), true) }, 'Select all'),
        h('button', { class: 'btn', type: 'button', id: 'pl-alloff', disabled: !n, onclick: () => tickLists(offs.map(x => x[0]), false) }, 'Deselect all'),
        h('span', { class: 'note', role: 'status', id: 'pl-ticked' }, n + ' of ' + lists(offs.length) + ' ticked to send')) : null,
      ...ed.file.playlists.map((r, i) => smartItem(i)),
      ...manual.map(manualItem),
      !ed.file.playlists.length && !manual.length ? h('p', { class: 'note' }, 'No playlists yet.') : null,
      hasDrive ? h('button', { class: 'lnk', type: 'button', id: 'mimport', onclick: () => choose('import') }, 'Import one from the player') : null);
  }

  // Counts and covers come one by one, after the list is on screen.
  async function ruleInfo(i) {
    if (!hasDrive || !ed.file.playlists[i]) return;
    try {
      const pv = await call('PreviewRule', state.root, normalize(ed.file.playlists[i]));
      pl.info['s' + i] = { n: pv.kept, over: pv.over, tracks: pv.sample };
    } catch (e) { delete pl.info['s' + i]; }
  }
  async function manualInfo(id) {
    try {
      const v = await call('ManualGet', state.root, id);
      pl.info['m' + id] = { n: v.count, tracks: v.entries.filter(e => e.path && !e.missing) };
    } catch (e) { delete pl.info['m' + id]; }
  }
  async function refreshManual() {
    manual = (await call('ManualList', state.root)) || [];
    if (state.manualId) await manualInfo(state.manualId);
    if (live()) drawList();
    dockPlaylists();
  }

  function drawPanel() {
    if (pl.kind === 'smart' && !ed.file.playlists[pl.idx]) pl.kind = '';
    if (pl.kind === 'manual' && !manual.some(m => m.id === state.manualId)) pl.kind = '';
    if (!pl.kind) {
      if (ed.file.playlists.length) { pl.kind = 'smart'; pl.idx = ed.idx = Math.max(0, Math.min(ed.idx, ed.file.playlists.length - 1)); }
      else if (manual.length) { pl.kind = 'manual'; state.manualId = manual[0].id; }
      else pl.kind = 'new';
      drawList();
    }
    panel.classList.toggle('plain', pl.kind === 'new');
    if (pl.kind === 'smart') return smartPanel();
    if (pl.kind === 'manual') return manualPanel(panel, live, { changed: refreshManual, gone: () => { pl.kind = ''; refreshManual().then(() => { drawPanel(); }); } });
    if (pl.kind === 'import') return manualImport(panel, live, id => { refreshManual().then(() => choose('manual', id)); });
    newPanel();
  }

  function newPanel() {
    const err = h('div', { class: 'err', role: 'alert', hidden: true });
    const way = (id, title, text, ic, off, fn) => h('button', { class: 'way', type: 'button', id, disabled: off, onclick: fn }, icon(ic, 28), h('b', null, title), h('span', null, text));
    const nameIn = h('input', { type: 'text', id: 'pl-name', placeholder: 'Name of the playlist', 'aria-label': 'Name of the playlist' });
    panel.replaceChildren(h('h2', null, 'How should it be filled?'), err, h('div', { class: 'ways' },
      way('pl-rule', 'By a rule', 'You describe the songs. It fills itself, and again each time you send.', 'rule', false, () => { const r = blankRule(ed.file); ed.file.playlists.push(r); choose('smart', ed.file.playlists.length - 1); }),
      way('pl-hand', 'By hand', hasDrive ? 'You pick the songs and their order from what is on the player.' : 'You pick the songs and their order. Connect the player first.', 'hand', !hasDrive, () => { ask.hidden = false; nameIn.focus(); }),
      way('pl-paste', 'From a song list', 'Paste a tracklist or a link to one of your Spotify playlists. It finds the songs you own.', 'words', false, () => showScreen('taste'))));
    const ask = h('form', { class: 'row', hidden: true, onsubmit: async e => {
      e.preventDefault();
      const name = nameIn.value.trim();
      if (!name) { nameIn.focus(); return; }
      try { const v = await call('ManualCreate', state.root, name); state.manualAdd = true; await refreshManual(); choose('manual', v.id); } catch (x) { err.hidden = false; err.textContent = msg(x); }
    } }, nameIn, h('button', { class: 'btn pri', type: 'submit', id: 'mnew' }, 'Create'));
    panel.append(ask);
  }

  /* The rule as a sentence. Edits stay in memory until Save; Revert drops them. */
  function smartPanel() {
    const i = pl.idx;
    const rule = JSON.parse(JSON.stringify(ed.file.playlists[i]));
    if (!rule.conditions) rule.conditions = [];
    const status = h('span', { class: 'note', role: 'status', id: 'pl-status' });
    const save = h('button', { class: 'btn pri', type: 'button', id: 'pl-save' }, 'Save');
    const revert = h('button', { class: 'btn line', type: 'button', id: 'pl-revert' }, 'Revert');
    const del = h('button', { class: 'btn line', type: 'button', id: 'pl-del' }, 'Delete');
    const name = h('input', { type: 'text', class: 'title-in', id: 'pn', 'aria-label': 'Name of the playlist', value: rule.name, oninput: e => { rule.name = e.target.value; changed(true); } });
    const line = h('div', { class: 'say', id: 'pl-say' });
    const opts = h('div', { class: 'row' });
    const pv = h('div', { class: 'matches', id: 'pv' });
    panel.replaceChildren(h('div', { class: 'row' }, name, del, revert, save), line, opts, status, pv);
    const marks = () => { const d = dirty(); save.disabled = revert.disabled = !d; status.textContent = d ? 'Not saved yet.' : ''; };

    let timer = 0;
    function changed(nameOnly) {
      ed.file.playlists[i] = setOff(normalize(rule), !!ed.file.playlists[i].off);
      marks();
      const b = listBox.querySelectorAll('.pl-row')[i];
      if (b) b.querySelector('b').textContent = rule.name || '(no name)';
      if (!nameOnly) { clearTimeout(timer); timer = setTimeout(preview, 250); }
    }

    function sentence() {
      const any = rule.match === 'any';
      const bits = [h('span', null, rule.conditions.length ? 'Every song where' : 'Every song on the player.')];
      rule.conditions.forEach((c, k) => {
        const spec = fieldSpecs.find(f => f.name === c.field) || fieldSpecs[0];
        const word = k ? h('button', { class: 'join', type: 'button', title: any ? 'Any of these is enough. Press to need all of them.' : 'All of these are needed. Press to accept any of them.', onclick: () => { rule.match = any ? 'all' : 'any'; sentence(); changed(); } }, any ? 'or' : 'and') : null;
        const field = h('select', { 'aria-label': 'field ' + (k + 1), onchange: e => { c.field = e.target.value; const s = fieldSpecs.find(f => f.name === c.field); if (!s.ops.includes(c.op)) c.op = s.ops[0]; sentence(); changed(); } },
          fieldSpecs.map(f => h('option', { value: f.name, selected: f.name === c.field }, f.name === 'added' ? 'it was added' : FIELD_LABEL[f.name] || f.name.replace(/_/g, ' '))));
        const op = spec.ops.length > 1 ? h('select', { class: 'op', 'aria-label': 'op ' + (k + 1), onchange: e => { c.op = e.target.value; changed(); } }, spec.ops.map(o => h('option', { value: o, selected: o === c.op }, opLabel(c.field, o)))) : h('span', null, opLabel(c.field, c.op));
        const val = h('input', { type: spec.numeric ? 'number' : 'text', 'aria-label': 'value ' + (k + 1), value: c.value, placeholder: spec.numeric ? '0' : 'type here', oninput: e => { c.value = e.target.value; changed(); } });
        bits.push(h('span', { class: 'cond' }, word, field, op, val, c.field === 'added' ? h('span', null, 'days') : null,
          h('button', { class: 'x', type: 'button', 'aria-label': 'Remove condition ' + (k + 1), onclick: () => { rule.conditions.splice(k, 1); sentence(); changed(); } }, '×')));
      });
      line.replaceChildren(...bits);
      const sort = h('select', { id: 'so', 'aria-label': 'Order', onchange: e => { rule.sort = e.target.value; changed(); } }, SORTS.map(([v, l]) => h('option', { value: v, selected: (rule.sort || 'album') === v }, l)));
      const limit = h('input', { type: 'number', id: 'li', min: 1, max: 999, placeholder: 'no limit', 'aria-label': 'Most songs (up to 999)', value: rule.limit || '', oninput: e => { rule.limit = parseInt(e.target.value, 10) || 0; changed(); } });
      opts.replaceChildren(h('button', { class: 'btn line', type: 'button', id: 'pl-cond', onclick: () => { rule.conditions.push({ field: 'genre', op: 'is', value: '' }); sentence(); changed(); const v = line.querySelector('.cond:last-child input'); if (v) v.focus(); } }, 'Add a condition'),
        sort, h('label', { class: 'lim' }, 'At most', limit));
    }

    async function preview() {
      if (!hasDrive) { pv.replaceChildren(h('p', { class: 'note' }, 'Connect the player to see which songs match.')); return; }
      let r;
      if (!pv.firstChild) pv.append(busy(state.scanned.has(state.root) ? 'Looking for songs' : 'Reading the player’s songs. This takes a minute the first time.'));
      try { r = await call('PreviewRule', state.root, normalize(rule)); } catch (e) { if (pv.isConnected) pv.replaceChildren(h('div', { class: 'warnbox' }, msg(e))); return; }
      if (!pv.isConnected) return;
      pl.info['s' + i] = { n: r.kept, over: r.over, tracks: r.sample };
      const old = listBox.querySelectorAll('.pl-row')[i];
      if (old) old.replaceWith(smartItem(i));
      const max = state.info ? state.info.maxTracks : 999;
      pv.replaceChildren(
        h('div', { class: 'row' }, h('h3', { id: 'cnt' }, songs(r.kept) + (r.kept === 1 ? ' matches' : ' match')), r.total > r.kept && !r.over ? h('span', { class: 'note' }, fmt(r.total) + ' match, the limit keeps ' + fmt(r.kept) + '.') : null, h('span', { class: 'sp' }),
          r.kept ? Preview.listButton(() => call('RulePlaylist', state.root, normalize(rule)), rule.name) : null),
        r.over ? h('div', { class: 'warnbox', id: 'wb', role: 'alert' }, h('div', null, h('b', null, 'The player holds ' + max + ' songs in one playlist.'), ' Only the first ' + max + ' in this order are written. Set a limit or add a condition to choose which ones.')) : null,
        h('div', { class: 'mt' }, r.sample.map((t, k) => h('div', { class: 'mtr' }, cover(state.root, t.path, t.album), h('span', { class: 'two-l' }, h('b', null, t.title), h('small', null, [t.artist || t.albumArtist, t.album].filter(Boolean).join(', '))), h('span', { class: 'no' }, t.year || ''), Preview.button(t, r.sample, k, rule.name)))),
        r.kept > r.sample.length ? h('p', { class: 'note' }, 'Showing the first ' + r.sample.length + '.') : null);
    }

    save.addEventListener('click', async () => {
      await pl.saving;
      try { await call('SaveRules', ed.file); ed.saved = JSON.stringify(ed.file); marks(); status.textContent = 'Saved.'; dock.done = ''; dockPlaylists(); dockDraw(); } catch (e) { status.textContent = ''; alert(msg(e)); }
    });
    revert.addEventListener('click', () => { ed.file = JSON.parse(ed.saved); pl.info = {}; drawList(); drawPanel(); counts(); });
    del.addEventListener('click', async () => {
      if (!confirm('Delete the playlist “' + rule.name + '”? A copy already written to the player stays there.')) return;
      const keep = JSON.stringify(ed.file);
      ed.file.playlists.splice(i, 1);
      await pl.saving;
      try { await call('SaveRules', ed.file); ed.saved = JSON.stringify(ed.file); } catch (e) { ed.file = JSON.parse(keep); alert(msg(e)); return; }
      pl.kind = ''; pl.info = {}; ed.idx = Math.max(0, i - 1);
      drawList(); drawPanel(); counts(); dockPlaylists();
    });
    sentence(); marks(); preview();
  }

  async function counts() {
    if (!hasDrive) return;
    for (let i = 0; i < ed.file.playlists.length && live(); i++) if (!pl.info['s' + i]) await ruleInfo(i);
    for (const m of manual) { if (!live()) return; if (!pl.info['m' + m.id]) await manualInfo(m.id); }
    if (live()) drawList();
  }

  drawList();
  if (hasDrive) {
    if (!state.scanned.has(state.root)) panel.replaceChildren(busy('Reading the player’s songs. A big library takes a minute the first time.'));
    await scanPlayer(false);
    if (!live()) return;
    manual = (await call('ManualList', state.root)) || [];
    if (!live()) return;
    drawList();
  }
  drawPanel();
  await counts();
}
