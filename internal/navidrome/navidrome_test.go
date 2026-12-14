package navidrome

import (
	"context"
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/zanidnik-lgtm/songbindle/internal/scrobble"
)

type fakeServer struct {
	mu        sync.Mutex
	scrobbles []string
	downloads int
	songs     []Song
}

func ok(body map[string]any) map[string]any {
	body["status"] = "ok"
	body["version"] = APIVersion
	return map[string]any{"subsonic-response": body}
}

func (f *fakeServer) handler(t *testing.T) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		sum := md5.Sum([]byte("secret" + q.Get("s")))
		if q.Get("u") != "ann" || q.Get("t") != hex.EncodeToString(sum[:]) {
			json.NewEncoder(w).Encode(map[string]any{"subsonic-response": map[string]any{"status": "failed", "error": map[string]any{"code": 40, "message": "Wrong username or password"}}})
			return
		}
		if q.Get("p") != "" {
			t.Errorf("the password was sent in clear")
		}
		f.mu.Lock()
		defer f.mu.Unlock()
		switch strings.TrimPrefix(r.URL.Path, "/rest/") {
		case "ping":
			json.NewEncoder(w).Encode(ok(map[string]any{"type": "navidrome", "serverVersion": "0.53.3"}))
		case "getAlbum":
			json.NewEncoder(w).Encode(ok(map[string]any{"album": map[string]any{"id": "al1", "name": "OK: Computer?", "song": f.songs}}))
		case "getAlbumList2":
			list := []any{map[string]any{"id": "al1", "name": "OK: Computer?", "playCount": 42}, map[string]any{"id": "al2", "name": "Kid A", "playCount": 7}}
			if q.Get("type") != "frequent" || q.Get("size") != "100" {
				list = nil
			}
			json.NewEncoder(w).Encode(ok(map[string]any{"albumList2": map[string]any{"album": list}}))
		case "getPlaylists":
			json.NewEncoder(w).Encode(ok(map[string]any{"playlists": map[string]any{"playlist": []any{map[string]any{"id": "p1", "name": "Mix", "songCount": 2}}}}))
		case "search3":
			var hits []Song
			for _, s := range f.songs {
				if strings.Contains(strings.ToLower(q.Get("query")), strings.ToLower(s.Title)) {
					hits = append(hits, s)
				}
			}
			json.NewEncoder(w).Encode(ok(map[string]any{"searchResult3": map[string]any{"song": hits}}))
		case "download":
			f.downloads++
			w.Header().Set("Content-Type", "audio/flac")
			w.Write([]byte("audio-of-" + q.Get("id")))
		case "getCoverArt":
			w.Header().Set("Content-Type", "image/jpeg")
			w.Write([]byte("jpeg"))
		case "scrobble":
			f.scrobbles = append(f.scrobbles, q.Get("id")+"@"+q.Get("time"))
			json.NewEncoder(w).Encode(ok(map[string]any{}))
		default:
			http.NotFound(w, r)
		}
	})
}

func setup(t *testing.T) (*fakeServer, *Client) {
	f := &fakeServer{songs: []Song{
		{ID: "s1", Title: "Airbag", Artist: "Radiohead", Album: "OK: Computer?", Track: 1, Suffix: "flac", Size: int64(len("audio-of-s1")), CoverArt: "al1"},
		{ID: "s2", Title: "Paranoid Android", Artist: "Radiohead", Album: "OK: Computer?", Track: 2, DiscNumber: 1, Suffix: "flac", Size: int64(len("audio-of-s2")), CoverArt: "al1"},
	}}
	srv := httptest.NewServer(f.handler(t))
	t.Cleanup(srv.Close)
	return f, &Client{BaseURL: srv.URL, User: "ann", Password: "secret"}
}

func TestNormalize(t *testing.T) {
	for in, want := range map[string]string{
		"music.example.com":              "https://music.example.com",
		"http://nas:4533/":               "http://nas:4533",
		"https://x.org/navidrome/rest/":  "https://x.org/navidrome",
		" https://x.org/nd?foo=1#frag  ": "https://x.org/nd",
	} {
		if got, err := Normalize(in); err != nil || got != want {
			t.Errorf("Normalize(%q) = %q, %v; want %q", in, got, err, want)
		}
	}
	for _, bad := range []string{"", "ftp://x", "http://"} {
		if _, err := Normalize(bad); err == nil {
			t.Errorf("Normalize(%q) accepted", bad)
		}
	}
}

func TestPingAndBadPassword(t *testing.T) {
	_, c := setup(t)
	info, err := c.Ping(context.Background())
	if err != nil || info.Type != "navidrome" {
		t.Fatalf("ping: %+v %v", info, err)
	}
	c.Password = "wrong"
	_, err = c.Ping(context.Background())
	if ae, ok := err.(*APIError); !ok || ae.Code != 40 {
		t.Fatalf("want auth error, got %v", err)
	}
}

func TestRelPathIsSafeForFAT(t *testing.T) {
	got := RelPath(Song{ID: "x", Title: "What?/Why: \"Now\"", Artist: "AC/DC", Album: "Back. ", Track: 3, DiscNumber: 2, Suffix: "MP3"})
	if got != "AC_DC/Back/2-03 What__Why_ _Now_.mp3" {
		t.Fatalf("got %q", got)
	}
	if RelPath(Song{ID: "y", Title: "", Artist: "", Album: "", Suffix: ""}) != "Unknown/Unknown/y.mp3" {
		t.Fatalf("empty tags: %q", RelPath(Song{ID: "y"}))
	}
}

func TestRunDownloadsOnceWithCoversAndPlaylists(t *testing.T) {
	f, c := setup(t)
	dir := t.TempDir()
	al, err := c.Album(context.Background(), "al1")
	if err != nil {
		t.Fatal(err)
	}
	job := Job{Dir: dir, Songs: append(al.Song, al.Song[0]), Covers: true,
		Playlists: []Playlist{{ID: "p1", Name: "Mix", Entry: []Song{al.Song[1], al.Song[0]}}}}
	res, err := c.Run(context.Background(), job, nil)
	if err != nil || res.Downloaded != 2 || res.Covers != 1 || res.Playlists != 1 {
		t.Fatalf("first run: %+v %v", res, err)
	}
	data, err := os.ReadFile(filepath.Join(dir, "Radiohead", "OK_ Computer_", "01 Airbag.flac"))
	if err != nil || string(data) != "audio-of-s1" {
		t.Fatalf("file: %q %v", data, err)
	}
	if _, err := os.Stat(filepath.Join(dir, "Radiohead", "OK_ Computer_", "cover.jpg")); err != nil {
		t.Fatal("no cover:", err)
	}
	m, _ := LoadManifest(dir)
	if len(m.Songs) != 2 || strings.Join(m.Playlists["p1"].Songs, ",") != "s2,s1" {
		t.Fatalf("manifest: %+v", m)
	}
	res, err = c.Run(context.Background(), job, nil)
	if err != nil || res.Downloaded != 0 || res.Present != 2 || f.downloads != 2 {
		t.Fatalf("second run downloaded again: %+v %v (downloads %d)", res, err, f.downloads)
	}
	matches, _ := filepath.Glob(filepath.Join(dir, "*", "*", "*"+partExt))
	if len(matches) != 0 {
		t.Fatalf("left part files: %v", matches)
	}
}

func TestSendPlaysMatchesAndNeverRepeats(t *testing.T) {
	f, c := setup(t)
	when := time.Date(2026, 12, 1, 20, 0, 0, 0, time.UTC).Unix()
	plays := []scrobble.Play{
		{Artist: "Radiohead", Album: "OK Computer", Title: "Airbag", Timestamp: when},
		{Artist: "Radiohead", Title: "Paranoid Android", Timestamp: when + 300},
		{Artist: "Someone Else", Title: "Airbag", Timestamp: when + 600}, // title only: not a match
		{Artist: "Nobody", Title: "Unknown Song", Timestamp: when + 900},
	}
	path := filepath.Join(t.TempDir(), "sent.json")
	sent, _ := LoadSentLog(path, c.BaseURL)
	save := func() error { return sent.Save(path) }
	res, err := c.SendPlays(context.Background(), plays, nil, sent, save, nil)
	if err != nil || res.Sent != 2 || res.Unmatched != 2 {
		t.Fatalf("first: %+v %v", res, err)
	}
	if f.scrobbles[0] != "s1@"+strconv.FormatInt(when*1000, 10) {
		t.Fatalf("scrobble time: %v", f.scrobbles)
	}
	sent2, _ := LoadSentLog(path, c.BaseURL)
	res, err = c.SendPlays(context.Background(), plays, nil, sent2, nil, nil)
	if err != nil || res.Sent != 0 || res.Already != 2 || len(f.scrobbles) != 2 {
		t.Fatalf("second sent again: %+v %v %v", res, err, f.scrobbles)
	}
	other, _ := LoadSentLog(path, "https://another.server")
	if len(other.Sent) != 0 {
		t.Fatal("the record of one server was used for another")
	}
}

func TestAlbumListKeepsTheServersOrder(t *testing.T) {
	_, c := setup(t)
	got, err := c.AlbumList(context.Background(), "frequent", 100)
	if err != nil || len(got) != 2 || got[0].ID != "al1" || got[0].PlayCount != 42 || got[1].ID != "al2" {
		t.Fatalf("%+v %v", got, err)
	}
	if _, err := c.AlbumList(context.Background(), "everything; drop", 10); err == nil {
		t.Fatal("an unknown list was asked for")
	}
}
