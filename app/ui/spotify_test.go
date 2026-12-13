package ui

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestSpotifyPlaylistThroughTheBindings(t *testing.T) {
	const own, other = "0123456789abcdefghijKL", "ZZZZ456789abcdefghijKL" // example test value, not a real ID
	revoked := false
	mux := http.NewServeMux()
	mux.HandleFunc("/api/token", func(w http.ResponseWriter, r *http.Request) {
		if revoked {
			w.WriteHeader(400)
			return
		}
		io.WriteString(w, `{"access_token":"acc-xyz","refresh_token":"ref-xyz","expires_in":3600}`) // example test value, not a real credential
	})
	mux.HandleFunc("/v1/playlists/", func(w http.ResponseWriter, r *http.Request) {
		switch {
		case !strings.HasSuffix(r.URL.Path, "/items"):
			io.WriteString(w, `{"name":"Late nights"}`)
		case strings.Contains(r.URL.Path, other):
			w.WriteHeader(403)
		default:
			io.WriteString(w, `{"total":2,"items":[{"item":{"type":"track","name":"Roads","artists":[{"name":"Portishead"},{"name":"Someone"}],"album":{"name":"Dummy"}}},{"item":null}]}`)
		}
	})
	srv := httptest.NewServer(mux)
	defer srv.Close()
	base := t.TempDir()
	t.Setenv("SONGBINDLE_CONFIG_DIR", base)
	t.Setenv("SONGBINDLE_SPOTIFY_URL", srv.URL+"/v1/")
	t.Setenv("SONGBINDLE_SPOTIFY_AUTH_URL", srv.URL+"/")
	a := New()
	a.OpenURL = func(u string) {
		p, _ := url.Parse(u)
		q := p.Query()
		go func() {
			if res, err := http.Get(q.Get("redirect_uri") + "?code=c&state=" + q.Get("state")); err == nil {
				res.Body.Close()
			}
		}()
	}

	if _, err := a.SpotifyConnect(); err == nil {
		t.Fatal("connected without a client ID")
	}
	save := func(id string) SettingsView {
		t.Helper()
		sv, err := a.SaveSettings(SettingsIn{DeviceColor: "black", DeviceModel: "auto", SpotifyClientID: &id})
		if err != nil {
			t.Fatal(err)
		}
		return sv
	}
	if sv := save("  client1234 "); !sv.SpotifyIDSet || sv.SpotifyIDTail != "1234" || sv.SpotifyConnected || !strings.HasPrefix(sv.SpotifyRedirect, "http://127.0.0.1:") {
		t.Fatalf("%+v", sv)
	}
	sv, err := a.SpotifyConnect()
	if err != nil || !sv.SpotifyConnected {
		t.Fatalf("%+v %v", sv, err)
	}
	if b, _ := json.Marshal(sv); strings.Contains(string(b), "xyz") || strings.Contains(string(b), "client1234") {
		t.Fatalf("the sign-in reached the page: %s", b)
	}

	p, err := a.TasteSpotify(own)
	if err != nil || p.Seed == nil || p.Seed.Kind != "spotify" || p.Seed.Name != "Late nights" || len(p.Seed.Tracks) != 1 || p.Skipped != 1 || p.Message == "" {
		t.Fatalf("%+v %v", p, err)
	}
	if tr := p.Seed.Tracks[0]; tr.Artist != "Portishead, Someone" || tr.Title != "Roads" || tr.Album != "Dummy" || p.Seed.Link != "https://open.spotify.com/playlist/"+own {
		t.Fatalf("%+v", p.Seed)
	}
	if _, err := a.TasteSpotify(other); err == nil || !strings.Contains(err.Error(), "belongs to someone else") {
		t.Fatal(err)
	}
	files, _ := os.ReadDir(base)
	for _, f := range files {
		if b, _ := os.ReadFile(filepath.Join(base, f.Name())); strings.Contains(string(b), "Roads") || strings.Contains(string(b), "acc-xyz") {
			t.Fatalf("%s holds Spotify's answer or the access token", f.Name())
		}
	}

	// Another setting keeps the sign-in; another client ID drops it.
	on := true
	if sv, err := a.SaveSettings(SettingsIn{DeviceColor: "red", DeviceModel: "auto", OnlineLookups: &on}); err != nil || !sv.SpotifyConnected {
		t.Fatalf("%+v %v", sv, err)
	}
	if sv := save("other9999"); sv.SpotifyConnected {
		t.Fatal("the sign-in outlived its client ID")
	}
	if _, err := a.SpotifyConnect(); err != nil {
		t.Fatal(err)
	}
	revoked = true
	if _, err := a.TasteSpotify(own); err == nil {
		t.Fatal("read with a withdrawn sign-in")
	}
	if sv, _ := a.Settings(); sv.SpotifyConnected || !sv.SpotifyIDSet {
		t.Fatalf("a withdrawn sign-in still shows as connected: %+v", sv)
	}
	if sv := save(""); sv.SpotifyIDSet {
		t.Fatal("the client ID was not removed")
	}
}

func TestSpotifyCancelGivesUpTheSignIn(t *testing.T) {
	t.Setenv("SONGBINDLE_CONFIG_DIR", t.TempDir())
	a := New()
	id := "client1234"
	if _, err := a.SaveSettings(SettingsIn{DeviceColor: "black", DeviceModel: "auto", SpotifyClientID: &id}); err != nil {
		t.Fatal(err)
	}
	a.OpenURL = func(string) { a.SpotifyCancel() }
	if sv, err := a.SpotifyConnect(); err != nil || sv.SpotifyConnected {
		t.Fatalf("%+v %v", sv, err)
	}
}
