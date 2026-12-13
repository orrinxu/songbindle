'use strict';
// "From a song list" (first called "From your taste"): seeds (a pasted list, a link to one of the person's own
// Spotify playlists, an Exportify or YouTube Music CSV)
// are matched against the music on the player. Offline: nothing leaves this
// computer. Last.fm: only artist names are sent, with the person's own key.
// Suggested playlists are saved as manual playlists. "Write to player" writes
// the ticked ones at once; "Review first" reviews them together with
// every other playlist. No AI model. Spotify is only asked for the
// playlist in a pasted link, once it is connected in Settings.

const tasteState = { seeds: [], stats: {}, engine: 'offline', useTags: false, proposals: null, picked: new Set(), nextId: 1, used: null, wrote: null };

function copyText(text) {
  if (navigator.clipboard && navigator.clipboard.writeText) {
    return navigator.clipboard.writeText(text).catch(() => copyFallback(text));
  }
  return Promise.resolve(copyFallback(text));
}
function copyFallback(text) {
  const ta = h('textarea', { style: 'position:fixed;opacity:0' });
  ta.value = text; document.body.append(ta); ta.select();
  try { document.execCommand('copy'); } finally { ta.remove(); }
}
const missingText = list => list.map(m => (m.artist ? m.artist + ' - ' : '') + m.title).join('\n');
const KIND_LABEL = { list: 'Pasted list', spotify: 'Spotify playlist', exportify: 'Exportify CSV', ytmusic: 'YT Music Takeout', csv: 'CSV' };

async function viewTaste(main, live) {
  const T = tasteState;
  const send = h('button', { class: 'btn', type: 'button', id: 'tsend', disabled: true, title: 'See what would change on the player before anything is written' }, 'Review first');
  const writeNow = h('button', { class: 'btn pri', type: 'button', id: 'twrite', disabled: true }, 'Write to player');
  const { content } = frame(main, 'From a song list', storagePicker(() => { T.proposals = null; T.wrote = null; showScreen('taste'); }), send, writeNow);
  if (needStorage(content)) return;
  content.classList.add('fill');
  content.style.gap = '14px';
  content.append(busy('Reading the library'));
  await call('ScanLibrary', state.root, false);
  if (!state.settings) state.settings = await call('Settings');
  if (!live()) return;

  const notice = h('div', { class: 'note', style: 'margin:0', id: 'tnotice', role: 'status' });
  const say = (t, bad) => { notice.className = bad ? 'err' : 'note'; notice.style.margin = '0'; notice.setAttribute('role', bad ? 'alert' : 'status'); notice.textContent = t; };
  const guard = async fn => { try { return await fn(); } catch (e) { say(msg(e), true); return null; } };

  const radio = (value, title, sub) => h('label', null,
    h('input', { type: 'radio', name: 'eng', value, checked: T.engine === value, onchange: () => { T.engine = value; T.proposals = null; drawAll(); } }),
    h('span', null, h('b', null, title), h('small', null, sub)));
  const eng = h('div', { class: 'eng', role: 'radiogroup', 'aria-label': 'Matching engine' },
    radio('offline', 'Offline', 'Match artists and tracks you already own. Nothing leaves this computer.'),
    radio('lastfm', 'Last.fm similar artists', 'Needs internet and your own Last.fm API key (Settings). Last.fm’s API terms reserve its similar-artists data for Pro subscribers. Finds artists close to your seeds that you own.'));
  const privacy = h('div', { class: 'note', style: 'margin:0' }, h('b', null, 'Privacy. '),
    'Offline sends nothing anywhere. With Last.fm, only artist names are sent to Last.fm. Track titles, file paths, your library and your playlists stay on this computer. Your key is stored here only. With Spotify connected, pasting a playlist link asks Spotify for that playlist only. No AI model is used.');

  const paste = h('textarea', { id: 'tpaste', rows: 5, spellcheck: 'false', placeholder: 'A link to one of your Spotify playlists, or\nArtist - Title, one per line\nBjörk - Hyperballad\nPortishead - Roads', 'aria-label': 'Paste a tracklist or a Spotify playlist link' });
  const seedsBox = h('div', { class: 'card', id: 'tseeds' });
  const sugBox = h('div', { class: 'col', style: 'overflow:auto;gap:8px', id: 'tsug' });
  const file = h('input', { type: 'file', accept: '.csv,text/csv', hidden: true, id: 'tfile' });

  async function addParsed(p) {
    if (p.message) say(p.message, !p.seed);
    if (!p.seed) return;
    p.seed.id = 's' + (T.nextId++);
    T.seeds.push(p.seed);
    T.proposals = null;
    await refreshStats();
    drawAll();
  }
  const addText = h('button', { class: 'btn', type: 'button', id: 'tadd', onclick: async () => {
    const txt = paste.value;
    if (!txt.trim()) { say('Paste a list first.', true); return; }
    const p = await guard(() => call('TasteParseText', 'Pasted list ' + (T.seeds.length + 1), txt));
    if (!p) return;
    if (p.playlists.length && state.settings && state.settings.spotifyConnected) { await addSpotify(p); return; }
    await addParsed(p);
    if (p.seed) paste.value = '';
  } }, 'Add list');

  // addSpotify reads the linked playlists one after the other. Links that fail
  // stay in the box.
  async function addSpotify(p) {
    const notes = [], failed = [];
    const left = [];
    addText.disabled = true;
    if (p.seed) await addParsed({ seed: p.seed });
    for (const id of p.playlists) {
      say('Reading the playlist from Spotify…');
      try {
        const r = await call('TasteSpotify', id);
        await addParsed({ seed: r.seed });
        notes.push(r.message || 'Read “' + r.seed.name + '”: ' + fmt(r.seed.tracks.length) + ' songs.');
      } catch (e) { failed.push(msg(e)); left.push('https://open.spotify.com/playlist/' + id); }
    }
    if (p.otherLinks) failed.push('Some links were not playlist links and were skipped.');
    addText.disabled = false;
    paste.value = left.join('\n');
    if (failed.length) state.settings = await call('Settings').catch(() => state.settings); // the sign-in may be gone
    say([...new Set([...failed, ...notes])].join(' '), failed.length > 0);
  }
  file.addEventListener('change', async () => {
    const f = file.files[0]; file.value = '';
    if (!f) return;
    const text = await f.text();
    const p = await guard(() => call('TasteParseCSV', f.name.replace(/\.csv$/i, ''), text));
    if (p) await addParsed(p);
  });

  async function refreshStats() {
    T.stats = {};
    if (!T.seeds.length) return;
    const st = await guard(() => call('TasteStats', state.root, T.seeds));
    (st || []).forEach(s => { T.stats[s.id] = s; });
  }

  function drawSeeds() {
    seedsBox.replaceChildren(...(T.seeds.length ? T.seeds.map(s => {
      const st = T.stats[s.id] || { matched: 0, total: s.tracks.length, missing: [] };
      const pct = st.total ? Math.round(100 * st.matched / st.total) : 0;
      return h('div', { class: 'seed' },
        h('div', { style: 'display:flex;gap:8px;align-items:baseline' }, h('b', null, s.name), h('span', { class: 'sp' }),
          h('span', { class: 'pill mute' }, KIND_LABEL[s.kind] || s.kind),
          h('button', { class: 'x', type: 'button', 'aria-label': 'Remove ' + s.name, onclick: () => { T.seeds = T.seeds.filter(x => x.id !== s.id); T.proposals = null; refreshStats().then(drawAll); } }, '×')),
        h('div', { class: 'note matched', style: 'margin:2px 0 0' }, fmt(s.tracks.length) + ' tracks · matched in your library: ' + st.matched + ' / ' + st.total),
        h('div', { class: 'meter', 'aria-label': pct + '% matched' }, h('i', { style: 'width:' + pct + '%' })),
        h('div', { style: 'display:flex;gap:8px;flex-wrap:wrap;margin-top:8px' },
          st.missing.length ? h('button', { class: 'btn', type: 'button', onclick: async () => { await copyText(missingText(st.missing)); say('Copied ' + st.missing.length + ' missing tracks.'); } }, 'Copy list of missing tracks') : null,
          s.link ? h('button', { class: 'btn', type: 'button', onclick: () => openExternal(s.link) }, 'Open in Spotify') : null,
          // Spotify's rules: its playlist and track names are always shown with its full logo and a link back.
          s.kind === 'spotify' ? h('span', { class: 'splogo', role: 'img', 'aria-label': 'Songs supplied by Spotify' }) : null));
    }) : [h('div', { class: 'empty', style: 'padding:20px' }, 'No lists yet. Paste a tracklist or import a CSV.')]));
  }

  function drawSuggestions() {
    const build = h('button', { class: 'btn led', type: 'button', id: 'tbuild', disabled: !T.seeds.length, onclick: run }, T.engine === 'lastfm' ? 'Ask Last.fm and build' : 'Build from what I own');
    const tags = T.engine === 'lastfm' ? h('label', { class: 'chk', style: 'gap:6px' }, h('input', { type: 'checkbox', id: 'ttags', checked: T.useTags, onchange: e => { T.useTags = e.target.checked; } }), 'Add Last.fm tags to the reason') : null;
    const keyMissing = T.engine === 'lastfm' && state.settings && !state.settings.lastfmKeySet;
    const head = h('div', { style: 'display:flex;gap:12px;align-items:center;flex-wrap:wrap' }, h('span', { class: 'label' }, 'Playlists it can make'), h('span', { class: 'sp' }), tags, build);
    const body = [];
    if (keyMissing) body.push(h('div', { class: 'warnbox', role: 'alert' }, h('span', { class: 'led warn', style: 'margin-top:6px' }), h('div', null, 'The Last.fm engine needs your own API key. ',
      h('button', { class: 'btn', type: 'button', onclick: () => showScreen('settings') }, 'Open Settings'))));
    if (T.proposals && !T.proposals.length) body.push(h('div', { class: 'empty' }, 'Nothing could be built: none of the seed tracks or similar artists are in this storage’s library.'));
    if (T.proposals && T.proposals.length > 1) body.push(h('div', { class: 'row' },
      h('button', { class: 'btn', type: 'button', id: 'tall', disabled: T.picked.size === T.proposals.length, onclick: () => { T.picked = new Set(T.proposals.map((_, i) => i)); drawSuggestions(); } }, 'Select all'),
      h('button', { class: 'btn', type: 'button', id: 'tnone', disabled: !T.picked.size, onclick: () => { T.picked = new Set(); drawSuggestions(); } }, 'Deselect all'),
      h('span', { class: 'note', role: 'status' }, T.picked.size + ' of ' + lists(T.proposals.length) + ' ticked')));
    (T.proposals || []).forEach((p, i) => body.push(proposalCard(p, i)));
    if (T.proposals && T.proposals.length) body.push(h('div', { class: 'note', style: 'margin:0' }, 'Nothing is written until you press Write to player, or approve it on the write review screen. Only the ticked playlists are written, and a playlist Songbindle did not make is never replaced.'));
    const w = T.wrote && h('div', { class: T.wrote.bad ? 'err' : 'note', style: 'margin:0', id: 'twrote', role: T.wrote.bad ? 'alert' : 'status' }, T.wrote.text);
    sugBox.replaceChildren(...[head, w, ...body].filter(Boolean));
    writeNow.disabled = !T.picked.size || !T.proposals;
    writeNow.textContent = T.picked.size > 1 ? 'Write ' + T.picked.size + ' to player' : 'Write to player';
    send.disabled = !T.picked.size;
  }

  function proposalCard(p, i) {
    const on = h('input', { type: 'checkbox', class: 'pick', 'aria-label': 'Include ' + p.name, checked: T.picked.has(i), onchange: e => { e.target.checked ? T.picked.add(i) : T.picked.delete(i); drawSuggestions(); } });
    const shown = p.tracks.slice(0, 5);
    return h('div', { class: 'card res', 'data-kind': p.kind },
      h('div', { style: 'padding:12px 14px 6px' },
        h('div', { style: 'display:flex;gap:10px;align-items:baseline' }, on, h('h4', { style: 'margin:0;font:600 17px var(--f-disp)' }, p.name), h('span', { class: 'sp' }), h('span', { class: 'pill' }, p.total + ' tracks')),
        h('div', { class: 'note because', style: 'margin:2px 0 0' }, p.because)),
      shown.map((t, j) => h('div', { class: 'rt' }, Preview.button(t, p.tracks, j, p.name), h('span', { class: 'pill' }, 'On player'), h('b', null, t.title), h('span', { style: 'color:var(--ink2)' }, t.artist))),
      p.missing && p.missing.length ? p.missing.slice(0, 3).map(m => h('div', { class: 'rt miss' }, h('span', { class: 'pill mute' }, 'Not on your player'), h('b', null, m.title), h('span', null, m.artist))) : null,
      h('div', { style: 'display:flex;gap:10px;padding:8px 14px;align-items:center' },
        h('span', { class: 'note', style: 'margin:0' }, (p.total > shown.length ? '+ ' + (p.total - shown.length) + ' more' : '') + (p.missing && p.missing.length ? ' · ' + p.missing.length + ' not on your player' : '')),
        h('span', { class: 'sp' }),
        Preview.listButton(() => p.tracks, p.name),
        p.missing && p.missing.length ? h('button', { class: 'btn copy-missing', type: 'button', onclick: async () => { await copyText(missingText(p.missing)); say('Copied ' + p.missing.length + ' missing tracks.'); } }, 'Copy list of missing tracks') : null));
  }

  async function run() {
    say(T.engine === 'lastfm' ? 'Asking Last.fm about your artists (cached answers are reused; about five requests a second)…' : 'Matching…');
    const r = await guard(() => call('TasteSuggest', state.root, T.seeds, T.engine, T.useTags));
    if (!r) return;
    T.wrote = null; T.proposals = r.proposals; T.picked = new Set(r.proposals.map((_, i) => i)); T.used = r;
    say(r.proposals.length + ' playlist' + (r.proposals.length === 1 ? '' : 's') + ' built' + (r.engine === 'lastfm' ? ' (' + r.requests + ' Last.fm request' + (r.requests === 1 ? '' : 's') + ')' : ' without leaving this computer') + '.');
    drawSuggestions();
  }

  const chosen = () => [...T.picked].sort((a, b) => a - b).map(i => ({ name: T.proposals[i].name, paths: T.proposals[i].tracks.map(t => t.path) }));
  writeNow.addEventListener('click', async () => {
    const items = chosen();
    writeNow.disabled = send.disabled = true;
    writeNow.textContent = 'Writing…';
    const quoted = l => l.map(n => '“' + n + '”').join(', ');
    try {
      const r = await call('TasteWrite', state.root, items);
      state.plan = null;
      const on = r.written.length + r.replaced.length;
      const parts = [];
      if (r.written.length) parts.push('Written to the player: ' + quoted(r.written) + '.');
      if (r.replaced.length) parts.push('Replaced its earlier version: ' + quoted(r.replaced) + '.');
      if (r.same.length) parts.push('Already on the player: ' + quoted(r.same) + '.');
      if (r.refused.length) parts.push('Not written: ' + quoted(r.refused) + '. The player already has a playlist with that name that Songbindle did not make. Rename yours on the Playlists screen.');
      if (on) parts.push('Eject the player and let it rebuild its database.');
      if (on && !state.styleSet) parts.push('The playlist format is not verified yet: run the check under Player, Playlist format, if the player does not show it.');
      T.wrote = { text: parts.join(' '), bad: r.refused.length > 0 };
    } catch (e) { T.wrote = { text: msg(e), bad: true }; }
    dockPlaylists();
    if (live()) { drawSuggestions(); sugBox.scrollTop = 0; }
  });

  send.addEventListener('click', async () => {
    const items = chosen();
    const names = await guard(() => call('TasteSend', state.root, items));
    if (names) { state.plan = null; showScreen('write'); }
  });

  function drawAll() { drawSeeds(); drawSuggestions(); }

  content.replaceChildren(h('div', null, h('button', { class: 'lnk', type: 'button', id: 'tback', onclick: () => showScreen('playlists') }, 'Back to your playlists')), eng, privacy,
    h('div', { style: 'display:grid;grid-template-columns:minmax(0,5fr) minmax(0,6fr);gap:22px;flex:1;min-height:0' },
      h('div', { class: 'col', style: 'overflow:auto' },
        h('span', { class: 'label' }, 'Songs you like'),
        h('div', { class: 'field' }, paste, h('div', { style: 'display:flex;gap:8px;align-items:center' }, addText,
          h('button', { class: 'btn', type: 'button', id: 'tchoose', onclick: () => file.click() }, 'Import a CSV…'), file), notice),
        h('div', { class: 'note', style: 'margin:0' }, 'Plain list: Artist - Title per line. CSV: an Exportify export, or the “music library songs” file from Google Takeout for YouTube Music. A Spotify playlist link works for your own playlists once Spotify is connected in Settings.'),
        h('span', { class: 'label' }, 'Your lists'), seedsBox),
      sugBox));
  await refreshStats();
  drawAll();
}
