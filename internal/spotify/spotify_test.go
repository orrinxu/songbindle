package spotify

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"
)

const (
	mine    = "0123456789abcdefghijKL" // example test value, not a real ID
	foreign = "ZZZZ456789abcdefghijKL" // example test value, not a real ID
)

// fake is Spotify: accounts and API in one server.
type fake struct {
	*httptest.Server
	refresh   string // the refresh token that works now
	access    string // the access token that works now
	serial    int
	rotate    bool
	challenge string
	songs     int
	limited   int    // answer 429 this many times
	after     string // with this Retry-After
	blocked   bool   // 403 for everything
	bare      bool   // a playlist of someone else answers 200 without items
	offsets   []string
}

func newFake(t *testing.T) *fake {
	f := &fake{refresh: "refresh-1", songs: 3, after: "0"} // example test value, not a real credential
	mux := http.NewServeMux()
	mux.HandleFunc("/api/token", func(w http.ResponseWriter, r *http.Request) {
		r.ParseForm()
		ok := r.Form.Get("client_id") == "client"
		switch r.Form.Get("grant_type") {
		case "authorization_code":
			sum := sha256.Sum256([]byte(r.Form.Get("code_verifier")))
			ok = ok && r.Form.Get("code") == "code-1" && base64.RawURLEncoding.EncodeToString(sum[:]) == f.challenge
		case "refresh_token":
			ok = ok && r.Form.Get("refresh_token") == f.refresh
		default:
			ok = false
		}
		if !ok {
			w.WriteHeader(400)
			io.WriteString(w, `{"error":"invalid_grant"}`)
			return
		}
		f.serial++
		f.access = fmt.Sprintf("access-%d", f.serial)                       // example test value, not a real credential
		out := map[string]any{"access_token": f.access, "expires_in": 3600} // example test value, not a real credential
		if f.rotate || r.Form.Get("grant_type") == "authorization_code" {
			f.refresh = fmt.Sprintf("refresh-%d", f.serial+1) // example test value, not a real credential
			out["refresh_token"] = f.refresh
		}
		json.NewEncoder(w).Encode(out)
	})
	mux.HandleFunc("/v1/playlists/", func(w http.ResponseWriter, r *http.Request) {
		if f.limited > 0 {
			f.limited--
			w.Header().Set("Retry-After", f.after)
			w.WriteHeader(429)
			return
		}
		if r.Header.Get("Authorization") != "Bearer "+f.access {
			w.WriteHeader(401)
			return
		}
		if f.blocked {
			w.WriteHeader(403)
			return
		}
		id, rest, _ := strings.Cut(strings.TrimPrefix(r.URL.Path, "/v1/playlists/"), "/")
		if id != mine && id != foreign {
			w.WriteHeader(404)
			return
		}
		if rest == "" {
			io.WriteString(w, `{"name":"Late nights"}`)
			return
		}
		if id == foreign {
			if f.bare {
				io.WriteString(w, `{"total":40}`)
				return
			}
			w.WriteHeader(403)
			return
		}
		f.offsets = append(f.offsets, r.URL.Query().Get("offset"))
		var off, lim int
		fmt.Sscan(r.URL.Query().Get("offset"), &off)
		fmt.Sscan(r.URL.Query().Get("limit"), &lim)
		rows := []any{}
		for i := off; i < f.songs && i < off+lim; i++ {
			song := map[string]any{"type": "track", "name": fmt.Sprintf("Song %d", i+1), "artists": []any{map[string]any{"name": "Björk"}, map[string]any{"name": "Thom Yorke"}}, "album": map[string]any{"name": "Album"}}
			switch i {
			case 1: // the older field name
				rows = append(rows, map[string]any{"track": song})
			case 2: // gone from Spotify
				rows = append(rows, map[string]any{"item": nil})
			case 3:
				rows = append(rows, map[string]any{"item": map[string]any{"type": "episode", "name": "A podcast"}})
			default:
				rows = append(rows, map[string]any{"item": song})
			}
		}
		json.NewEncoder(w).Encode(map[string]any{"total": f.songs, "items": rows})
	})
	f.Server = httptest.NewServer(mux)
	t.Cleanup(f.Close)
	return f
}

func (f *fake) client() *Client {
	return &Client{ClientID: "client", Refresh: f.refresh, APIURL: f.URL + "/v1/", AuthURL: f.URL + "/"}
}

func TestPlaylistID(t *testing.T) {
	for _, s := range []string{
		"https://open.spotify.com/playlist/" + mine,
		"https://open.spotify.com/playlist/" + mine + "?si=0a1b2c",
		"open.spotify.com/intl-el/playlist/" + mine,
		"https://open.spotify.com/embed/playlist/" + mine,
		"https://open.spotify.com/user/nick/playlist/" + mine,
		"spotify:playlist:" + mine,
		"spotify:user:nick:playlist:" + mine,
		"My list: https://open.spotify.com/playlist/" + mine + " !",
	} {
		if id, ok := PlaylistID(s); !ok || id != mine {
			t.Errorf("%s: %q %v", s, id, ok)
		}
	}
	for _, s := range []string{
		"", "https://open.spotify.com/album/" + mine, "spotify:track:" + mine, "https://spotify.link/abc",
		"https://open.spotify.com/playlist/short", "https://open.spotify.com/playlist/" + mine + "XX",
		"https://open.spotify.com/playlist/../me", "https://example.com/playlist/" + mine,
	} {
		if id, ok := PlaylistID(s); ok {
			t.Errorf("%s was read as %q", s, id)
		}
	}
}

func TestPlaylistReadsEveryPageInOrder(t *testing.T) {
	f := newFake(t)
	f.songs = 120
	p, err := f.client().Playlist(context.Background(), mine)
	if err != nil {
		t.Fatal(err)
	}
	if p.Name != "Late nights" || len(p.Tracks) != 118 || p.Skipped != 2 || strings.Join(f.offsets, ",") != "0,50,100" {
		t.Fatalf("%q, %d songs, %d skipped, pages %v", p.Name, len(p.Tracks), p.Skipped, f.offsets)
	}
	if a, z := p.Tracks[0], p.Tracks[117]; a.Title != "Song 1" || a.Album != "Album" || strings.Join(a.Artists, "|") != "Björk|Thom Yorke" || p.Tracks[1].Title != "Song 2" || z.Title != "Song 120" {
		t.Fatalf("%+v … %+v", a, z)
	}
}

func TestEmptyPlaylistIsNotSomeoneElses(t *testing.T) {
	f := newFake(t)
	f.songs = 0
	if p, err := f.client().Playlist(context.Background(), mine); err != nil || len(p.Tracks) != 0 {
		t.Fatalf("%+v %v", p, err)
	}
}

func TestSomeoneElsesPlaylistIsExplained(t *testing.T) {
	for _, bare := range []bool{false, true} {
		f := newFake(t)
		f.bare = bare
		_, err := f.client().Playlist(context.Background(), foreign)
		var not *NotYours
		if !errors.As(err, &not) || not.Name != "Late nights" || !strings.Contains(err.Error(), "new playlist of your own") {
			t.Fatalf("bare %v: %v", bare, err)
		}
	}
}

func TestRefusalsAndMissingPlaylists(t *testing.T) {
	f := newFake(t)
	if _, err := f.client().Playlist(context.Background(), "aaaaaaaaaaaaaaaaaaaaaa"); !errors.Is(err, ErrNotFound) {
		t.Fatal(err)
	}
	if _, err := f.client().Playlist(context.Background(), "../me"); !errors.Is(err, ErrNotFound) || f.serial != 1 {
		t.Fatalf("an ID that is none must not be sent: %v, %d sign-ins", err, f.serial)
	}
	f.blocked = true
	if _, err := f.client().Playlist(context.Background(), mine); !errors.Is(err, ErrRefused) {
		t.Fatal(err)
	}
	c := f.client()
	c.Refresh = ""
	if _, err := c.Playlist(context.Background(), mine); !errors.Is(err, ErrSignIn) {
		t.Fatal(err)
	}
	c = f.client()
	c.ClientID = ""
	if _, err := c.Playlist(context.Background(), mine); !errors.Is(err, ErrNoClient) {
		t.Fatal(err)
	}
	f.Close()
	if _, err := f.client().Playlist(context.Background(), mine); !errors.Is(err, ErrOffline) {
		t.Fatal(err)
	}
}

func TestAReplacedRefreshTokenIsKept(t *testing.T) {
	f := newFake(t)
	f.rotate = true
	c := f.client()
	var saved []string
	c.SaveRefresh = func(s string) error { saved = append(saved, s); return nil }
	if _, err := c.Playlist(context.Background(), mine); err != nil {
		t.Fatal(err)
	}
	f.access = "withdrawn" // a 401 in the middle: renewed once, with the new token
	if _, err := c.Playlist(context.Background(), mine); err != nil {
		t.Fatal(err)
	}
	if len(saved) != 2 || saved[1] != f.refresh {
		t.Fatalf("saved %v, works %q", saved, f.refresh)
	}
	f.refresh = "revoked" // example test value, not a real credential
	f.access = "withdrawn"
	_, err := c.Playlist(context.Background(), mine)
	if !errors.Is(err, ErrSignIn) || strings.Contains(err.Error(), "refresh-") {
		t.Fatal(err)
	}
}

func TestRateLimit(t *testing.T) {
	f := newFake(t)
	f.limited = 2
	if _, err := f.client().Playlist(context.Background(), mine); err != nil {
		t.Fatal(err)
	}
	f.limited, f.after = 1, "3600"
	start := time.Now()
	if _, err := f.client().Playlist(context.Background(), mine); !errors.Is(err, ErrRate) || time.Since(start) > 5*time.Second {
		t.Fatal(err)
	}
}

// browser approves (or not) on the page SignIn opens.
func (f *fake) browser(t *testing.T, answer func(state string) url.Values) func(string) {
	return func(open string) {
		u, err := url.Parse(open)
		if err != nil {
			t.Error(err)
			return
		}
		q := u.Query()
		f.challenge = q.Get("code_challenge")
		back := q.Get("redirect_uri")
		if !strings.HasPrefix(back, "http://127.0.0.1:") || !strings.HasSuffix(back, "/callback") || q.Get("scope") != Scopes || q.Get("client_id") != "client" || q.Get("code_challenge_method") != "S256" {
			t.Errorf("opened %s", open)
		}
		go func() {
			if res, err := http.Get(back + "?code=code-1&state=wrong"); err == nil {
				res.Body.Close()
				if res.StatusCode != 400 {
					t.Errorf("a wrong state got %d", res.StatusCode)
				}
			}
			res, err := http.Get(back + "?" + answer(q.Get("state")).Encode())
			if err != nil {
				t.Error(err)
				return
			}
			defer res.Body.Close()
			if b, _ := io.ReadAll(res.Body); strings.Contains(string(b), "code-1") || !strings.Contains(string(b), "close this tab") {
				t.Errorf("page: %s", b)
			}
		}()
	}
}

func TestSignIn(t *testing.T) {
	f := newFake(t)
	c := f.client()
	c.Refresh = ""
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	tok, err := c.SignIn(ctx, f.browser(t, func(s string) url.Values { return url.Values{"code": {"code-1"}, "state": {s}} }))
	if err != nil || tok == "" || tok != f.refresh {
		t.Fatalf("%q %v", tok, err)
	}
	if p, err := c.Playlist(ctx, mine); err != nil || len(p.Tracks) != 2 {
		t.Fatalf("%+v %v", p, err)
	}

	c = f.client()
	c.Refresh = ""
	if _, err := c.SignIn(ctx, f.browser(t, func(s string) url.Values { return url.Values{"error": {"access_denied"}, "state": {s}} })); !errors.Is(err, ErrDenied) {
		t.Fatal(err)
	}
	if _, err := c.SignIn(ctx, f.browser(t, func(s string) url.Values { return url.Values{"code": {"not-it"}, "state": {s}} })); !errors.Is(err, ErrExchange) {
		t.Fatal(err)
	}
	short, stop := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer stop()
	if _, err := c.SignIn(short, func(string) {}); !errors.Is(err, ErrTimeout) {
		t.Fatal(err)
	}
	given, up := context.WithCancel(context.Background())
	if _, err := c.SignIn(given, func(string) { up() }); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
}
