'use strict';
// Settings card for Spotify playlist links: the client ID of the person's own
// Spotify app, and the sign-in that happens in the browser. The sign-in is
// stored in settings.json on this computer and never sent to this page.

const SPOTIFY_APPS_URL = 'https://developer.spotify.com/dashboard';

function spotifyCard(sv, save, status) {
  const fail = e => { status.textContent = ''; alert(msg(e)); };
  const row = (...kids) => h('div', { style: 'display:flex;gap:8px;align-items:center;flex-wrap:wrap' }, ...kids);
  const note = (...kids) => h('div', { class: 'note', style: 'margin:0' }, ...kids);

  const idIn = h('input', { type: 'text', id: 'spid', autocomplete: 'off', spellcheck: 'false', 'aria-label': 'Spotify client ID', style: 'width:340px',
    placeholder: sv.spotifyIdSet ? 'saved client ID ends …' + sv.spotifyIdTail : 'Paste your Spotify Client ID' });
  const saveId = h('button', { class: 'btn pri', type: 'button', id: 'spsave', onclick: async () => {
    const v = idIn.value.trim();
    if (!v) { status.textContent = 'Paste the client ID first.'; return; }
    if (await save({ spotifyClientId: v }, 'Spotify client ID saved on this computer.')) showScreen('settings');
  } }, 'Save ID');
  const clearId = h('button', { class: 'btn', type: 'button', id: 'spclear', disabled: !sv.spotifyIdSet, onclick: async () => {
    if (await save({ spotifyClientId: '' }, 'Spotify client ID and sign-in removed.')) showScreen('settings');
  } }, 'Remove ID');

  const cancel = h('button', { class: 'btn', type: 'button', id: 'sp-cancel', hidden: true, onclick: () => call('SpotifyCancel').catch(fail) }, 'Cancel');
  const connect = h('button', { class: 'btn', type: 'button', id: 'sp-connect', disabled: !sv.spotifyIdSet, onclick: async () => {
    connect.disabled = true; cancel.hidden = false;
    status.textContent = 'Spotify opened in your browser: approve Songbindle there.';
    let r = null;
    try { r = await call('SpotifyConnect'); } catch (e) { fail(e); }
    connect.disabled = false; cancel.hidden = true;
    if (!r) return;
    state.settings = r;
    status.textContent = r.spotifyConnected ? 'Connected to Spotify.' : 'The sign-in was cancelled.';
    if (connect.isConnected) showScreen('settings'); // not when another screen is open by now
  } }, sv.spotifyConnected ? 'Connect again' : 'Connect Spotify');
  const disc = h('button', { class: 'btn', type: 'button', id: 'sp-disconnect', disabled: !sv.spotifyConnected, onclick: async () => {
    try { await call('SpotifyDisconnect'); showScreen('settings'); } catch (e) { fail(e); }
  } }, 'Disconnect');

  return h('div', { class: 'card', id: 'spotify-card', style: 'padding:18px;display:flex;flex-direction:column;gap:12px' },
    h('h3', { style: 'margin:0;font:400 20px var(--f-disp)' }, 'Spotify playlist links'),
    note('Optional. Lets “Paste a song list” read a link to one of your own Spotify playlists and build it from the music you own. Spotify gives the songs only of playlists you own or collaborate on, and asks for a Spotify Premium account and a client ID of your own (Songbindle ships none). Songbindle can only read your playlists. Spotify is told which playlist to read, nothing about your library; no music is downloaded.'),
    h('ol', { class: 'note', style: 'margin:0;padding-left:20px' },
      h('li', null, 'Open your Spotify developer dashboard and create an app, for example “My Songbindle”. Tick Web API. ',
        h('button', { class: 'btn', type: 'button', id: 'sp-dash', onclick: () => openExternal(SPOTIFY_APPS_URL) }, 'Open the dashboard')),
      h('li', null, 'Redirect URI, exactly: ', h('span', { class: 'mono', id: 'sp-redirect', style: 'user-select:text' }, sv.spotifyRedirect), ' ',
        h('button', { class: 'btn', type: 'button', id: 'sp-copy', onclick: async () => { await copyText(sv.spotifyRedirect); status.textContent = 'Redirect URI copied.'; } }, 'Copy')),
      h('li', null, 'Copy the app’s Client ID into the box below. The client secret is not needed. Then press Connect Spotify.')),
    row(idIn, saveId, clearId, h('span', { class: 'pill' + (sv.spotifyIdSet ? '' : ' mute') }, sv.spotifyIdSet ? 'ID saved' : 'No ID')),
    row(connect, cancel, disc, h('span', { class: 'pill' + (sv.spotifyConnected ? '' : ' mute'), id: 'sp-state' }, sv.spotifyConnected ? 'Connected' : 'Not connected')));
}
