package ui

import (
	"context"
	"errors"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/zanidnik-lgtm/songbindle/internal/config"
	"github.com/zanidnik-lgtm/songbindle/internal/device"
	"github.com/zanidnik-lgtm/songbindle/internal/drive"
	"github.com/zanidnik-lgtm/songbindle/internal/manual"
	"github.com/zanidnik-lgtm/songbindle/internal/navidrome"
	"github.com/zanidnik-lgtm/songbindle/internal/scrobble"
	musicsync "github.com/zanidnik-lgtm/songbindle/internal/sync"
)

// Navidrome. Two directions:
//
//   - server -> player: albums and playlists are downloaded into a folder on
//     this computer (the mirror), which is one of the PC library folders, and
//     ticked. The usual review and Send copy them to the player; nothing here
//     writes to the player. Downloaded playlists become hand-made playlists of
//     the storage (NavidromePlaylistsToPlayer) once their songs are on it.
//   - player -> server: the plays in the player's .scrobbler.log are recorded
//     on the server (NavidromeScrobbleSend), each play only once.

type ndState struct {
	mu     sync.Mutex
	cancel func()
	last   NavidromeStatus
	route  ndRoute // the address that answered last
}

// NavidromeStatus is the state of the download.
type NavidromeStatus struct {
	Phase    string             `json:"phase"` // idle, download, cover, done
	Progress navidrome.Progress `json:"progress"`
	Result   *navidrome.Result  `json:"result,omitempty"`
	Error    string             `json:"error,omitempty"`
}

// ndRouteTTL is how long a working address is used before the home address is tried again.
const ndRouteTTL = 3 * time.Minute

type ndRoute struct {
	key   string // the settings the route was found for
	route navidrome.Route
	at    time.Time
}

func ndRoutes(st config.Settings) []navidrome.Route {
	return []navidrome.Route{
		{Name: "home", BaseURL: st.NavidromeURL, Wait: 2 * time.Second}, // on the home network it answers at once
		{Name: "away", BaseURL: st.NavidromeRemoteURL, Wait: 8 * time.Second},
	}
}

// ndServerKey names the server whatever address reaches it (for the record of sent plays).
func ndServerKey(st config.Settings) string {
	addr := st.NavidromeURL
	if addr == "" {
		addr = st.NavidromeRemoteURL
	}
	return addr + "|" + st.NavidromeUser
}

// ndClient returns a client for the address that answers now: home first, then
// away. The choice is kept for a few minutes.
func (a *App) ndClient() (*navidrome.Client, config.Settings, error) {
	st, err := a.cfg.LoadSettings()
	if err != nil {
		return nil, st, err
	}
	if (st.NavidromeURL == "" && st.NavidromeRemoteURL == "") || st.NavidromePassword == "" {
		return nil, st, errors.New("connect your Navidrome server in Settings first")
	}
	key := st.NavidromeURL + "\x00" + st.NavidromeRemoteURL + "\x00" + st.NavidromeUser + "\x00" + st.NavidromePassword
	a.nd.mu.Lock()
	r := a.nd.route
	a.nd.mu.Unlock()
	if r.key != key || time.Since(r.at) > ndRouteTTL {
		ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		route, err := navidrome.Pick(ctx, ndRoutes(st), st.NavidromeUser, st.NavidromePassword)
		if err != nil {
			return nil, st, err
		}
		r = ndRoute{key: key, route: route, at: time.Now()}
		a.nd.mu.Lock()
		a.nd.route = r
		a.nd.mu.Unlock()
	}
	return &navidrome.Client{BaseURL: r.route.BaseURL, User: st.NavidromeUser, Password: st.NavidromePassword}, st, nil
}

// ndForget drops the remembered address, so the next call tries home again
// (after a call failed: the network may have changed).
func (a *App) ndForget() {
	a.nd.mu.Lock()
	a.nd.route = ndRoute{}
	a.nd.mu.Unlock()
}

// ndVia says which address is in use: "home", "away" or "" when none was tried lately.
func (a *App) ndVia() string {
	a.nd.mu.Lock()
	defer a.nd.mu.Unlock()
	if a.nd.route.at.IsZero() || time.Since(a.nd.route.at) > ndRouteTTL {
		return ""
	}
	return a.nd.route.route.Name
}

// defaultMirror is ~/Music/Songbindle Navidrome.
func defaultMirror() string {
	home, err := os.UserHomeDir()
	if err != nil {
		return filepath.Join(os.TempDir(), "Songbindle Navidrome")
	}
	return filepath.Join(home, "Music", "Songbindle Navidrome")
}

// NavidromeConnect checks the address, user name and password with the server
// and saves them. The download folder is created and added to the PC library
// folders. An empty password keeps the saved one (for changing only the folder).
func (a *App) NavidromeConnect(home, away, user, password, dir string) (SettingsView, error) {
	var homeURL, awayURL string
	var err error
	if strings.TrimSpace(home) != "" {
		if homeURL, err = navidrome.Normalize(home); err != nil {
			return SettingsView{}, errors.New("home address: " + err.Error())
		}
	}
	if strings.TrimSpace(away) != "" {
		if awayURL, err = navidrome.Normalize(away); err != nil {
			return SettingsView{}, errors.New("away address: " + err.Error())
		}
	}
	if homeURL == "" && awayURL == "" {
		return SettingsView{}, errors.New("type the address of your Navidrome server")
	}
	user = strings.TrimSpace(user)
	if user == "" {
		return SettingsView{}, errors.New("type your Navidrome user name")
	}
	if password == "" {
		st, _ := a.cfg.LoadSettings()
		// The saved password is only reused for the same account on an address
		// it was saved for, never sent to a server it was not typed for.
		sameHome := homeURL != "" && st.NavidromeURL == homeURL
		sameAway := awayURL != "" && st.NavidromeRemoteURL == awayURL
		newAddr := (homeURL != "" && homeURL != st.NavidromeURL && homeURL != st.NavidromeRemoteURL) ||
			(awayURL != "" && awayURL != st.NavidromeRemoteURL && awayURL != st.NavidromeURL)
		if st.NavidromeUser == user && (sameHome || sameAway) && !newAddr {
			password = st.NavidromePassword
		}
	}
	if password == "" {
		return SettingsView{}, errors.New("type your Navidrome password")
	}
	// One address answering is enough: at home the away address may not, and the other way round.
	st := config.Settings{NavidromeURL: homeURL, NavidromeRemoteURL: awayURL}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	route, err := navidrome.Pick(ctx, ndRoutes(st), user, password)
	if err != nil {
		return SettingsView{}, err
	}
	dir = strings.TrimSpace(dir)
	if dir == "" {
		dir = defaultMirror()
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return SettingsView{}, errors.New("could not make the download folder " + dir + ": " + err.Error())
	}
	v, err := a.editLibraries(func(st *config.Settings) error {
		// A previous download folder stays a library folder: what is in it may still be wanted.
		st.NavidromeURL, st.NavidromeRemoteURL, st.NavidromeUser, st.NavidromePassword, st.NavidromeDir = homeURL, awayURL, user, password, dir
		st.LibraryFolders = append(st.LibraryFolders, dir)
		return nil
	})
	if err != nil {
		return v, err
	}
	a.nd.mu.Lock()
	a.nd.route = ndRoute{key: homeURL + "\x00" + awayURL + "\x00" + user + "\x00" + password, route: route, at: time.Now()}
	a.nd.mu.Unlock()
	v.NavidromeVia = route.Name
	return v, nil
}

// NavidromeDisconnect forgets the password. The address, user name and the
// download folder (and what is in it) stay.
func (a *App) NavidromeDisconnect() (SettingsView, error) {
	return a.editLibraries(func(st *config.Settings) error {
		st.NavidromePassword = ""
		return nil
	})
}

// NavidromeCatalog is what the Navidrome page lists.
type NavidromeCatalog struct {
	Server    string               `json:"server"`
	Via       string               `json:"via"` // "home" or "away"
	Albums    []navidrome.Album    `json:"albums"`
	Playlists []navidrome.Playlist `json:"playlists"`
	// Downloaded holds the ids of albums whose songs are all in the download
	// folder or were sent to the player from it; Sent, those all sent and removed.
	Downloaded []string `json:"downloaded"`
	Sent       []string `json:"sent"`
}

// NavidromeBrowse lists the server's albums and playlists.
func (a *App) NavidromeBrowse() (*NavidromeCatalog, error) {
	c, st, err := a.ndClient()
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	albums, err := c.Albums(ctx)
	if err != nil {
		a.ndForget()
		return nil, err
	}
	pls, err := c.Playlists(ctx)
	if err != nil {
		a.ndForget()
		return nil, err
	}
	out := &NavidromeCatalog{Server: c.BaseURL, Via: a.ndVia(), Albums: albums, Playlists: pls, Downloaded: []string{}, Sent: []string{}}
	if out.Albums == nil {
		out.Albums = []navidrome.Album{}
	}
	if out.Playlists == nil {
		out.Playlists = []navidrome.Playlist{}
	}
	if m, err := navidrome.LoadManifest(st.NavidromeDir); err == nil && st.NavidromeDir != "" {
		have, sent := map[string]int{}, map[string]int{}
		for _, e := range m.Songs {
			have[albumKey(e.Artist, e.Album)]++
			if e.Cleaned {
				sent[albumKey(e.Artist, e.Album)]++
			}
		}
		for _, al := range albums {
			k := albumKey(al.Artist, al.Name)
			if al.SongCount > 0 && have[k] >= al.SongCount {
				out.Downloaded = append(out.Downloaded, al.ID)
			}
			if al.SongCount > 0 && sent[k] >= al.SongCount {
				out.Sent = append(out.Sent, al.ID)
			}
		}
	}
	return out, nil
}

func albumKey(artist, album string) string { return strings.ToLower(artist + "\x00" + album) }

// NavidromeAlbumList is one of the server's ready-made lists: "frequent"
// (most played), "recent", "newest", "starred", "highest" or "random".
func (a *App) NavidromeAlbumList(kind string, size int) ([]navidrome.Album, error) {
	c, _, err := a.ndClient()
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	return c.AlbumList(ctx, kind, size)
}

// NavidromeAlbum returns one album with its songs.
func (a *App) NavidromeAlbum(id string) (navidrome.Album, error) {
	c, _, err := a.ndClient()
	if err != nil {
		return navidrome.Album{}, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	return c.Album(ctx, id)
}

// NavidromePlaylist returns one playlist with its songs.
func (a *App) NavidromePlaylist(id string) (navidrome.Playlist, error) {
	c, _, err := a.ndClient()
	if err != nil {
		return navidrome.Playlist{}, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	return c.Playlist(ctx, id)
}

// NavidromeCoverURL is the address of a cover on the server, for the page to
// show. It carries a token for the saved password (never the password itself).
func (a *App) NavidromeCoverURL(coverArt string, size int) (string, error) {
	c, _, err := a.ndClient()
	if err != nil {
		return "", err
	}
	return c.CoverURL(coverArt, size)
}

// NavidromeDownloadStart downloads the songs of the given albums and playlists
// into the download folder, in the backgroua.nd. Progress arrives as
// "navidrome:progress" events and the end as "navidrome:done". The downloaded
// songs are ticked in the PC library, ready for the next Sea.nd.
func (a *App) NavidromeDownloadStart(albumIDs, playlistIDs []string) error {
	c, st, err := a.ndClient()
	if err != nil {
		return err
	}
	if st.NavidromeDir == "" {
		return errors.New("choose a download folder in Settings first")
	}
	if len(albumIDs)+len(playlistIDs) == 0 {
		return errors.New("tick an album or a playlist first")
	}
	a.nd.mu.Lock()
	if a.nd.cancel != nil {
		a.nd.mu.Unlock()
		return errors.New("a Navidrome download is already running")
	}
	ctx, cancel := context.WithCancel(context.Background())
	a.nd.cancel = cancel
	a.nd.last = NavidromeStatus{Phase: "download"}
	a.nd.mu.Unlock()

	set := func(s NavidromeStatus) {
		a.nd.mu.Lock()
		a.nd.last = s
		a.nd.mu.Unlock()
		a.emit("navidrome:progress", s)
	}
	go func() {
		final := NavidromeStatus{Phase: "done"}
		defer func() {
			if final.Error != "" {
				a.ndForget() // the network may have changed: try home again next time
			}
			cancel()
			a.nd.mu.Lock()
			a.nd.cancel = nil
			a.nd.last = final
			a.nd.mu.Unlock()
			a.emit("navidrome:done", final)
		}()
		job := navidrome.Job{Dir: st.NavidromeDir, Covers: true}
		for _, id := range albumIDs {
			al, err := c.Album(ctx, id)
			if err != nil {
				final.Error = err.Error()
				return
			}
			job.Songs = append(job.Songs, al.Song...)
		}
		for _, id := range playlistIDs {
			pl, err := c.Playlist(ctx, id)
			if err != nil {
				final.Error = err.Error()
				return
			}
			job.Songs = append(job.Songs, pl.Entry...)
			job.Playlists = append(job.Playlists, pl)
		}
		res, err := c.Run(ctx, job, func(p navidrome.Progress) {
			if p.Phase != "done" {
				set(NavidromeStatus{Phase: p.Phase, Progress: p})
			}
		})
		final.Result = &res
		final.Progress = navidrome.Progress{Phase: "done"}
		if err != nil {
			final.Error = err.Error()
			return
		}
		if err := a.tickMirrored(st.NavidromeDir, job.Songs); err != nil {
			final.Error = "downloaded, but the songs could not be ticked: " + err.Error()
		}
	}()
	return nil
}

// tickMirrored adds the job's downloaded songs to the "tick to send" selection
// and drops the cached PC scan, so the Music page sees them.
func (a *App) tickMirrored(dir string, songs []navidrome.Song) error {
	m, err := navidrome.LoadManifest(dir)
	if err != nil {
		return err
	}
	a.sy.selMu.Lock()
	defer a.sy.selMu.Unlock()
	sel, err := a.cfg.LoadSelection()
	if err != nil {
		return err
	}
	var paths []string
	if sel != nil {
		paths = sel.Paths
	}
	have := map[string]bool{}
	for _, p := range paths {
		have[strings.ToLower(p)] = true
	}
	for _, s := range songs {
		if e, ok := m.Songs[s.ID]; ok && !have[strings.ToLower(e.Rel)] {
			have[strings.ToLower(e.Rel)] = true
			paths = append(paths, e.Rel)
		}
	}
	if err := a.cfg.SaveSelection(paths); err != nil {
		return err
	}
	a.sy.mu.Lock()
	a.sy.scan = nil
	a.sy.mu.Unlock()
	return nil
}

// NavidromeDownloadCancel stops the download; the file being downloaded is dropped.
func (a *App) NavidromeDownloadCancel() {
	a.nd.mu.Lock()
	defer a.nd.mu.Unlock()
	if a.nd.cancel != nil {
		a.nd.cancel()
	}
}

// NavidromeDownloadStatus says whether a download is running, and how the last one ended.
func (a *App) NavidromeDownloadStatus() NavidromeStatus {
	a.nd.mu.Lock()
	defer a.nd.mu.Unlock()
	if a.nd.last.Phase == "" {
		return NavidromeStatus{Phase: "idle"}
	}
	return a.nd.last
}

// NavidromePlaylistResult is what NavidromePlaylistsToPlayer did.
type NavidromePlaylistResult struct {
	Name    string `json:"name"`
	Tracks  int    `json:"tracks"`  // songs of the playlist on the storage now
	Missing int    `json:"missing"` // songs not on the storage yet (send them first)
	Created bool   `json:"created"`
}

// NavidromePlaylistsToPlayer makes (or refreshes) one hand-made playlist on the
// storage at root for each downloaded Navidrome playlist, with the songs that
// are on the storage now. Like any hand-made playlist it is written to the
// player by the next Sea.nd.
func (a *App) NavidromePlaylistsToPlayer(root string) ([]NavidromePlaylistResult, error) {
	st, err := a.cfg.LoadSettings()
	if err != nil {
		return nil, err
	}
	if st.NavidromeDir == "" {
		return nil, errors.New("connect your Navidrome server in Settings first")
	}
	m, err := navidrome.LoadManifest(st.NavidromeDir)
	if err != nil {
		return nil, err
	}
	if len(m.Playlists) == 0 {
		return []NavidromePlaylistResult{}, nil
	}
	c, err := a.scan(root, false)
	if err != nil {
		return nil, err
	}
	musicDir := device.MusicDir(root)
	if musicDir == "" {
		musicDir = "MUSIC"
	}
	onPlayer := map[string]string{}
	for _, t := range c.tracks {
		onPlayer[strings.ToLower(t.Path)] = t.Path
	}
	key := a.storageKey(root)
	smart := a.smartNames()

	var pls []navidrome.SavedPlaylist
	for _, p := range m.Playlists {
		pls = append(pls, p)
	}
	sort.Slice(pls, func(i, j int) bool { return pls[i].Name < pls[j].Name })

	a.mu.Lock()
	defer a.mu.Unlock()
	store := a.mstore()
	f, err := store.Load()
	if err != nil {
		return nil, err
	}
	out := []NavidromePlaylistResult{}
	for _, sp := range pls {
		r := NavidromePlaylistResult{Name: sp.Name}
		var paths []string
		for _, id := range sp.Songs {
			e, ok := m.Songs[id]
			if !ok {
				r.Missing++
				continue
			}
			if real, ok := onPlayer[strings.ToLower(path.Join(musicDir, e.Rel))]; ok {
				paths = append(paths, real)
			} else {
				r.Missing++
			}
		}
		var p *manual.Playlist
		for i := range f.Playlists {
			if f.Playlists[i].Origin == "navidrome" && f.Playlists[i].Storage == key && strings.EqualFold(f.Playlists[i].Name, sp.Name) {
				p = &f.Playlists[i]
			}
		}
		if p == nil {
			p, err = f.Create(sp.Name, key, "navidrome", smart)
			if err != nil {
				return out, errors.New(sp.Name + ": " + err.Error())
			}
			r.Created = true
		}
		p.Entries = nil
		if len(paths) > 0 {
			if _, _, err := p.Add(0, paths); err != nil {
				return out, errors.New(sp.Name + ": " + err.Error())
			}
		}
		r.Tracks = p.Count()
		out = append(out, r)
	}
	return out, store.Save(f)
}

// NavidromeScrobbleResult is what NavidromeScrobbleSend did.
type NavidromeScrobbleResult struct {
	Root string `json:"root"`
	navidrome.ScrobbleResult
}

// NavidromeScrobbleSend records the listened plays in the scrobbler log at
// root on the Navidrome server. Plays sent before are skipped, so it is safe to
// press again; the log is not changed. Progress arrives as "navidrome:scrobble" events.
func (a *App) NavidromeScrobbleSend(root string) (NavidromeScrobbleResult, error) {
	res := NavidromeScrobbleResult{Root: root}
	if !a.knownRoot(root) {
		return res, errors.New("choose one of the connected storages")
	}
	c, st, err := a.ndClient()
	if err != nil {
		return res, err
	}
	log, err := scrobble.ReadLogFile(filepath.Join(root, drive.ScrobblerLog), time.Local)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return res, errors.New("there is no scrobbler log on this storage")
		}
		return res, err
	}
	if len(log.Plays) == 0 {
		return res, errors.New("the log holds no listened plays")
	}
	var m *navidrome.Manifest
	if st.NavidromeDir != "" {
		m, _ = navidrome.LoadManifest(st.NavidromeDir)
	}
	sentPath := filepath.Join(a.cfg.Dir, "navidrome-scrobbles.json")
	sent, err := navidrome.LoadSentLog(sentPath, ndServerKey(st))
	if err != nil {
		return res, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Minute)
	defer cancel()
	r, err := c.SendPlays(ctx, log.Plays, m, sent, func() error { return sent.Save(sentPath) }, func(done, total int) {
		a.emit("navidrome:scrobble", map[string]int{"done": done, "total": total})
	})
	res.ScrobbleResult = r
	if err != nil || r.Failed > 0 {
		a.ndForget()
	}
	return res, err
}

// navidromeKept returns the downloads that were removed from this computer
// after they reached the player, as paths under the library folders, so a
// sync keeps them on the player. Only when the download folder is a library
// folder of this scan (that is where those paths belong).
func (a *App) navidromeKept(sc *musicsync.Scan) []string {
	st, err := a.cfg.LoadSettings()
	if err != nil || st.NavidromeDir == "" {
		return nil
	}
	inScan := false
	for _, l := range sc.Libs {
		inScan = inScan || strings.EqualFold(filepath.Clean(l), filepath.Clean(st.NavidromeDir))
	}
	if !inScan {
		return nil
	}
	m, err := navidrome.LoadManifest(st.NavidromeDir)
	if err != nil {
		return nil
	}
	return m.Kept()
}

// navidromeCleanup runs after a sync that finished: with the setting on, it
// removes from the download folder each song that the player's record says
// Songbindle copied from that folder, at the same size. The songs leave the
// "tick to send" selection, and the PC scan is read again next time.
func (a *App) navidromeCleanup(p *musicsync.Plan) (int, string) {
	st, err := a.cfg.LoadSettings()
	if err != nil || !st.NavidromeCleanup || st.NavidromeDir == "" {
		return 0, ""
	}
	mirror := filepath.Clean(st.NavidromeDir)
	used := false
	for _, l := range p.Libs {
		used = used || strings.EqualFold(filepath.Clean(l), mirror)
	}
	if !used {
		return 0, ""
	}
	d, err := drive.Open(p.Root)
	if err != nil {
		return 0, "could not read the player's record: " + err.Error()
	}
	copied := map[string]drive.MusicEntry{}
	for _, e := range d.MusicEntries() {
		copied[strings.ToLower(e.Path)] = e
	}
	m, err := navidrome.LoadManifest(mirror)
	if err != nil {
		return 0, err.Error()
	}
	removed, err := m.Cleanup(mirror, func(rel string, size int64) bool {
		e, ok := copied[strings.ToLower(p.MusicDir+"/"+rel)]
		if !ok || !strings.EqualFold(filepath.Clean(e.From), mirror) || e.Size != size {
			return false
		}
		_, serr := os.Stat(filepath.Join(p.Root, filepath.FromSlash(e.Path)))
		return serr == nil
	})
	msg := ""
	if err != nil {
		msg = "removing downloads from this computer: " + err.Error()
	}
	if len(removed) > 0 {
		gone := map[string]bool{}
		for _, r := range removed {
			gone[strings.ToLower(r)] = true
		}
		a.sy.selMu.Lock()
		if sel, err := a.cfg.LoadSelection(); err == nil && sel != nil {
			var keep []string
			for _, s := range sel.Paths {
				if !gone[strings.ToLower(s)] {
					keep = append(keep, s)
				}
			}
			a.cfg.SaveSelection(keep)
		}
		a.sy.selMu.Unlock()
		a.sy.mu.Lock()
		a.sy.scan = nil
		a.sy.mu.Unlock()
	}
	return len(removed), msg
}
