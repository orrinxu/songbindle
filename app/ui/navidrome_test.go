package ui

import (
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	musicsync "github.com/zanidnik-lgtm/songbindle/internal/sync"
)

func fakeNavidrome(t *testing.T, scrobbles *atomic.Int32) *httptest.Server {
	songs := []map[string]any{
		{"id": "s1", "title": "One", "artist": "A", "album": "Al", "track": 1, "suffix": "mp3", "size": 11, "coverArt": "al1"},
		{"id": "s2", "title": "Three", "artist": "B", "album": "Bl", "track": 1, "suffix": "mp3", "size": 11},
	}
	ok := func(w http.ResponseWriter, body map[string]any) {
		body["status"] = "ok"
		json.NewEncoder(w).Encode(map[string]any{"subsonic-response": body})
	}
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		sum := md5.Sum([]byte("pw" + q.Get("s")))
		if q.Get("t") != hex.EncodeToString(sum[:]) {
			json.NewEncoder(w).Encode(map[string]any{"subsonic-response": map[string]any{"status": "failed", "error": map[string]any{"code": 40, "message": "bad"}}})
			return
		}
		switch strings.TrimPrefix(r.URL.Path, "/rest/") {
		case "ping":
			ok(w, map[string]any{"type": "navidrome"})
		case "getAlbumList2":
			ok(w, map[string]any{"albumList2": map[string]any{"album": []any{map[string]any{"id": "al1", "name": "Al", "artist": "A", "songCount": 1}}}})
		case "getPlaylists":
			ok(w, map[string]any{"playlists": map[string]any{"playlist": []any{map[string]any{"id": "p1", "name": "Road Trip", "songCount": 2}}}})
		case "getAlbum":
			ok(w, map[string]any{"album": map[string]any{"id": "al1", "name": "Al", "song": songs[:1]}})
		case "getPlaylist":
			ok(w, map[string]any{"playlist": map[string]any{"id": "p1", "name": "Road Trip", "entry": []any{songs[1], songs[0]}}})
		case "search3":
			var hits []any
			for _, s := range songs {
				if strings.Contains(q.Get("query"), s["title"].(string)) {
					hits = append(hits, s)
				}
			}
			ok(w, map[string]any{"searchResult3": map[string]any{"song": hits}})
		case "download":
			w.Header().Set("Content-Type", "audio/mpeg")
			w.Write([]byte("audio-" + q.Get("id") + "!!!")[:11])
		case "getCoverArt":
			w.Header().Set("Content-Type", "image/jpeg")
			w.Write([]byte("jpeg"))
		case "scrobble":
			scrobbles.Add(1)
			ok(w, map[string]any{})
		default:
			http.NotFound(w, r)
		}
	}))
}

func TestNavidromeDownloadPlaylistsAndScrobbles(t *testing.T) {
	base := t.TempDir()
	player := filepath.Join(base, "player")
	os.MkdirAll(filepath.Join(player, "MUSIC"), 0o755)
	os.WriteFile(filepath.Join(player, ".scrobbler.log"), []byte(testLog), 0o644)
	var scrobbles atomic.Int32
	srv := fakeNavidrome(t, &scrobbles)
	defer srv.Close()
	t.Setenv("SONGBINDLE_CONFIG_DIR", filepath.Join(base, "cfg"))
	t.Setenv("SONGBINDLE_DRIVE", player)
	a := New()
	a.Storages()

	if _, err := a.NavidromeConnect(srv.URL, "", "ann", "wrong", ""); err == nil {
		t.Fatal("a wrong password was saved")
	}
	mirror := filepath.Join(base, "mirror")
	v, err := a.NavidromeConnect(srv.URL+"/rest/", "", "ann", "pw", mirror)
	if err != nil || !v.NavidromeConnected || v.NavidromeDir != mirror || v.NavidromeVia != "home" {
		t.Fatalf("connect: %+v %v", v, err)
	}
	if len(v.LibraryFolders) != 1 || v.LibraryFolders[0].Path != mirror {
		t.Fatalf("the download folder is not a library folder: %+v", v.LibraryFolders)
	}
	raw, _ := os.ReadFile(filepath.Join(base, "cfg", "settings.json"))
	if !strings.Contains(string(raw), "navidromePassword") {
		t.Fatal("password not saved")
	}
	if b, _ := json.Marshal(v); strings.Contains(string(b), `"pw"`) {
		t.Fatal("the password was sent to the page")
	}

	cat, err := a.NavidromeBrowse()
	if err != nil || len(cat.Albums) != 1 || len(cat.Playlists) != 1 || len(cat.Downloaded) != 0 {
		t.Fatalf("browse: %+v %v", cat, err)
	}
	if err := a.NavidromeDownloadStart([]string{"al1"}, []string{"p1"}); err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(5 * time.Second)
	for a.NavidromeDownloadStatus().Phase != "done" && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	st := a.NavidromeDownloadStatus()
	if st.Error != "" || st.Result == nil || st.Result.Downloaded != 2 || st.Result.Playlists != 1 {
		t.Fatalf("download: %+v %+v", st, st.Result)
	}
	sel, _ := a.cfg.LoadSelection()
	if sel == nil || len(sel.Paths) != 2 {
		t.Fatalf("downloaded songs not ticked: %+v", sel)
	}
	if cat, _ := a.NavidromeBrowse(); len(cat.Downloaded) != 1 {
		t.Fatalf("album not marked downloaded: %+v", cat.Downloaded)
	}

	// Before the songs are on the player, the playlist is empty.
	res, err := a.NavidromePlaylistsToPlayer(player)
	if err != nil || len(res) != 1 || res[0].Tracks != 0 || res[0].Missing != 2 || !res[0].Created {
		t.Fatalf("playlists before send: %+v %v", res, err)
	}
	// Stand in for Send: copy the mirror under MUSIC/.
	for _, rel := range sel.Paths {
		data, _ := os.ReadFile(filepath.Join(mirror, filepath.FromSlash(rel)))
		dst := filepath.Join(player, "MUSIC", filepath.FromSlash(rel))
		os.MkdirAll(filepath.Dir(dst), 0o755)
		os.WriteFile(dst, data, 0o644)
	}
	if _, err := a.scan(player, true); err != nil {
		t.Fatal(err)
	}
	res, err = a.NavidromePlaylistsToPlayer(player)
	if err != nil || len(res) != 1 || res[0].Tracks != 2 || res[0].Missing != 0 || res[0].Created {
		t.Fatalf("playlists after send: %+v %v", res, err)
	}
	list, _ := a.ManualList(player)
	if len(list) != 1 || list[0].Name != "Road Trip" {
		t.Fatalf("manual playlists: %+v", list)
	}

	// The log has two listened plays (One by A, Three by B).
	sr, err := a.NavidromeScrobbleSend(player)
	if err != nil || sr.Sent != 2 || scrobbles.Load() != 2 {
		t.Fatalf("scrobble: %+v %v", sr, err)
	}
	sr, err = a.NavidromeScrobbleSend(player)
	if err != nil || sr.Sent != 0 || sr.Already != 2 || scrobbles.Load() != 2 {
		t.Fatalf("scrobbles sent twice: %+v %v", sr, err)
	}
}

func TestNavidromeFallsBackToTheAwayAddress(t *testing.T) {
	base := t.TempDir()
	var scrobbles atomic.Int32
	away := fakeNavidrome(t, &scrobbles)
	defer away.Close()
	gone := httptest.NewServer(http.NotFoundHandler())
	home := gone.URL
	gone.Close() // nothing listens at the home address now: we are away
	t.Setenv("SONGBINDLE_CONFIG_DIR", filepath.Join(base, "cfg"))
	a := New()
	v, err := a.NavidromeConnect(home, away.URL, "ann", "pw", filepath.Join(base, "mirror"))
	if err != nil || v.NavidromeVia != "away" || v.NavidromeURL != home || v.NavidromeRemoteURL != away.URL {
		t.Fatalf("connect: %+v %v", v, err)
	}
	cat, err := a.NavidromeBrowse()
	if err != nil || cat.Via != "away" || cat.Server != away.URL {
		t.Fatalf("browse: %+v %v", cat, err)
	}
	// Back home: the home address answers again once the remembered route is dropped.
	a.ndForget()
	st, _ := a.cfg.LoadSettings()
	st.NavidromeURL = away.URL // stands in for the home server answering
	a.cfg.SaveSettings(st)
	if cat, err := a.NavidromeBrowse(); err != nil || cat.Via != "home" {
		t.Fatalf("back home: %+v %v", cat, err)
	}
	if _, err := a.NavidromeConnect(home, "", "ann", "pw", ""); err == nil || !strings.Contains(err.Error(), "could not reach") {
		t.Fatalf("no address answering: %v", err)
	}
}

func TestNavidromeCleanupAfterSendKeepsSongsOnThePlayer(t *testing.T) {
	base := t.TempDir()
	player := filepath.Join(base, "player")
	os.MkdirAll(filepath.Join(player, "MUSIC"), 0o755)
	var scrobbles atomic.Int32
	srv := fakeNavidrome(t, &scrobbles)
	defer srv.Close()
	t.Setenv("SONGBINDLE_CONFIG_DIR", filepath.Join(base, "cfg"))
	t.Setenv("SONGBINDLE_DRIVE", player)
	a := New()
	a.Storages()
	mirror := filepath.Join(base, "mirror")
	if _, err := a.NavidromeConnect(srv.URL, "", "ann", "pw", mirror); err != nil {
		t.Fatal(err)
	}
	on := true
	if _, err := a.SaveSettings(SettingsIn{DeviceColor: "black", DeviceModel: "auto", NavidromeCleanup: &on}); err != nil {
		t.Fatal(err)
	}
	waitND := func() NavidromeStatus {
		deadline := time.Now().Add(5 * time.Second)
		for a.NavidromeDownloadStatus().Phase != "done" && time.Now().Before(deadline) {
			time.Sleep(10 * time.Millisecond)
		}
		return a.NavidromeDownloadStatus()
	}
	if err := a.NavidromeDownloadStart([]string{"al1"}, []string{"p1"}); err != nil {
		t.Fatal(err)
	}
	if st := waitND(); st.Error != "" || st.Result.Downloaded != 2 {
		t.Fatalf("download: %+v", st)
	}

	send := func(remove bool) SyncStatus {
		pv, err := a.SyncPlan(player, SyncIn{Options: musicsync.Options{Remove: remove}, Rescan: true})
		if err != nil {
			t.Fatal(err)
		}
		if pv.Pending() == 0 {
			return SyncStatus{Phase: "nothing", Result: &musicsync.Result{}}
		}
		if err := a.SyncStart(pv.ID); err != nil {
			t.Fatal(err)
		}
		deadline := time.Now().Add(10 * time.Second)
		for a.SyncStatus().Phase != "done" && time.Now().Before(deadline) {
			time.Sleep(10 * time.Millisecond)
		}
		return a.SyncStatus()
	}
	st := send(false)
	if st.Error != "" || st.Result.Copied != 2 || st.NavidromeCleaned != 2 {
		t.Fatalf("send: %+v %+v", st, st.Result)
	}
	if _, err := os.Stat(filepath.Join(player, "MUSIC", "A", "Al", "01 One.mp3")); err != nil {
		t.Fatal("not on the player:", err)
	}
	if ents, _ := os.ReadDir(mirror); len(ents) != 1 || ents[0].Name() != ".songbindle-navidrome.json" {
		t.Fatalf("download folder not emptied: %v", ents)
	}
	if sel, _ := a.cfg.LoadSelection(); sel != nil && len(sel.Paths) != 0 {
		t.Fatalf("cleaned songs still ticked: %v", sel.Paths)
	}

	// With "remove what is gone from the PC" on, the cleaned songs stay on the player.
	pv, err := a.SyncPlan(player, SyncIn{Options: musicsync.Options{Remove: true}, Rescan: true})
	if err != nil || pv.Remove != 0 || pv.Kept < 2 {
		t.Fatalf("plan after cleanup: remove %d kept %d %v", pv.Remove, pv.Kept, err)
	}

	// Downloading the same album again does not fetch what is already on the player.
	if err := a.NavidromeDownloadStart([]string{"al1"}, nil); err != nil {
		t.Fatal(err)
	}
	if st := waitND(); st.Error != "" || st.Result.Downloaded != 0 || st.Result.Sent != 1 {
		t.Fatalf("second download: %+v", st.Result)
	}
	if cat, _ := a.NavidromeBrowse(); len(cat.Sent) != 1 {
		t.Fatalf("album not marked sent: %+v", cat.Sent)
	}
	// Playlists still resolve against the player.
	res, err := a.NavidromePlaylistsToPlayer(player)
	if err != nil || len(res) != 1 || res[0].Tracks != 2 {
		t.Fatalf("playlists: %+v %v", res, err)
	}
}
