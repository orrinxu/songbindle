// Package spotify reads the track list of one Spotify playlist through the
// official Web API, with the person's own client ID and sign-in (Authorization
// Code with PKCE: no client secret). It asks for read-only playlist scopes and
// nothing else. Spotify gives an app like this the tracks only of playlists the
// signed-in person owns or collaborates on. Nothing Spotify sends is written to
// disk, and tokens never appear in an error.
package spotify

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const (
	DefaultAPIURL  = "https://api.spotify.com/v1/"
	DefaultAuthURL = "https://accounts.spotify.com/"

	pageSize = 50
	maxPages = 220 // a playlist holds at most about 10,000 tracks
	maxWait  = 15 * time.Second
)

var (
	ErrNoClient = errors.New("no Spotify client ID: add yours in Settings")
	ErrSignIn   = errors.New("not signed in to Spotify: press Connect Spotify in Settings")
	ErrOffline  = errors.New("could not reach Spotify: no internet, or Spotify is down")
	ErrRate     = errors.New("Spotify says too many requests: wait a few minutes and try again")
	ErrNotFound = errors.New("Spotify does not know this playlist: check the link. A private playlist of someone else, and the playlists Spotify makes itself, look the same from here")
	ErrRefused  = errors.New("Spotify refused the request: the client ID must belong to an account with Spotify Premium, and your account must be listed under User Management in its Spotify dashboard")
	errUnread   = errors.New("Spotify sent an answer Songbindle could not read")
)

// NotYours is the error for a playlist whose details Spotify gives but whose
// tracks it keeps back.
type NotYours struct{ Name string }

func (e *NotYours) Error() string {
	n := "This playlist"
	if e.Name != "" {
		n = "“" + e.Name + "”"
	}
	return n + " belongs to someone else, and Spotify only gives Songbindle the tracks of playlists you own or collaborate on. In Spotify, select its songs, add them to a new playlist of your own, and paste the link of that one."
}

var (
	playlistRe = regexp.MustCompile(`(?i)(?:open\.spotify\.com/(?:intl-[a-z-]+/)?(?:embed/)?(?:user/[^/\s]+/)?playlist/|spotify:(?:user:[^:\s]+:)?playlist:)([0-9a-z]+)`)
	idRe       = regexp.MustCompile(`^[0-9A-Za-z]{22}$`)
)

// PlaylistID finds the playlist ID in a link or a spotify: address.
func PlaylistID(s string) (string, bool) {
	m := playlistRe.FindStringSubmatch(s)
	if m == nil || !idRe.MatchString(m[1]) {
		return "", false
	}
	return m[1], true
}

// Track is one song of a playlist.
type Track struct {
	Artists []string
	Title   string
	Album   string
}

// Playlist is a playlist's name and songs, in order.
type Playlist struct {
	ID      string
	Name    string
	Tracks  []Track
	Skipped int // podcast episodes and songs Spotify no longer has
}

// Client talks to Spotify. Empty addresses and a nil HTTP get defaults.
type Client struct {
	ClientID string
	Refresh  string // the saved refresh token
	APIURL   string
	AuthURL  string
	HTTP     *http.Client
	// SaveRefresh is called when Spotify replaces the refresh token: the old
	// one stops working, so the new one has to be kept.
	SaveRefresh func(token string) error

	access  string
	expires time.Time
}

func or(s, def string) string {
	if s == "" {
		return def
	}
	return s
}

func (c *Client) http() *http.Client {
	if c.HTTP != nil {
		return c.HTTP
	}
	return &http.Client{Timeout: 20 * time.Second}
}

// do sends a request and returns the status, headers and body. Its error never
// holds the request: that is where the tokens are.
func (c *Client) do(req *http.Request) (int, http.Header, []byte, error) {
	req.Header.Set("User-Agent", "Songbindle (playlist tool)")
	res, err := c.http().Do(req)
	if err != nil {
		if ctxErr := req.Context().Err(); errors.Is(ctxErr, context.Canceled) {
			return 0, nil, nil, ctxErr
		}
		return 0, nil, nil, ErrOffline
	}
	defer res.Body.Close()
	body, err := io.ReadAll(io.LimitReader(res.Body, 16<<20))
	if err != nil {
		return 0, nil, nil, ErrOffline
	}
	return res.StatusCode, res.Header, body, nil
}

// get reads one API address. It renews the access token when it has run out or
// is refused (once), and waits when Spotify asks for a short pause.
func (c *Client) get(ctx context.Context, path string, q url.Values, out any) error {
	renewed := false
	for waits := 0; ; {
		if c.access == "" || time.Now().After(c.expires) {
			if err := c.renew(ctx); err != nil {
				return err
			}
			renewed = true
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, or(c.APIURL, DefaultAPIURL)+path+"?"+q.Encode(), nil)
		if err != nil {
			return errUnread
		}
		req.Header.Set("Authorization", "Bearer "+c.access)
		code, head, body, err := c.do(req)
		if err != nil {
			return err
		}
		switch {
		case code == http.StatusOK:
			if json.Unmarshal(body, out) != nil {
				return errUnread
			}
			return nil
		case code == http.StatusUnauthorized && !renewed:
			c.access = ""
		case code == http.StatusUnauthorized:
			return ErrSignIn
		case code == http.StatusForbidden:
			return ErrRefused
		case code == http.StatusNotFound || code == http.StatusBadRequest:
			return ErrNotFound
		case code == http.StatusTooManyRequests:
			secs, err := strconv.Atoi(head.Get("Retry-After"))
			wait := time.Duration(secs) * time.Second
			if err != nil || secs < 0 || wait > maxWait || waits == 3 {
				return ErrRate
			}
			waits++
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-time.After(wait):
			}
		case code >= 500:
			return ErrOffline
		default:
			return fmt.Errorf("Spotify answered with an error (%d)", code)
		}
	}
}

type itemsPage struct {
	Total int       `json:"total"`
	Items []itemRow `json:"items"`
}

// itemRow is one line of a playlist. "track" is the older name of "item".
type itemRow struct {
	Item  *item `json:"item"`
	Track *item `json:"track"`
}

type item struct {
	Type    string `json:"type"`
	Name    string `json:"name"`
	Artists []struct {
		Name string `json:"name"`
	} `json:"artists"`
	Album struct {
		Name string `json:"name"`
	} `json:"album"`
}

// Playlist reads a playlist's name and all its songs.
func (c *Client) Playlist(ctx context.Context, id string) (*Playlist, error) {
	if !idRe.MatchString(id) {
		return nil, ErrNotFound
	}
	var head struct {
		Name string `json:"name"`
	}
	if err := c.get(ctx, "playlists/"+id, url.Values{"fields": {"name"}}, &head); err != nil {
		return nil, err
	}
	p := &Playlist{ID: id, Name: strings.TrimSpace(head.Name)}
	for page, offset := 0, 0; page < maxPages; page++ {
		var r itemsPage
		q := url.Values{"limit": {strconv.Itoa(pageSize)}, "offset": {strconv.Itoa(offset)}}
		if err := c.get(ctx, "playlists/"+id+"/items", q, &r); err != nil {
			// The details came through, so a refusal here is about the tracks.
			if errors.Is(err, ErrRefused) || errors.Is(err, ErrNotFound) {
				return nil, &NotYours{Name: p.Name}
			}
			return nil, err
		}
		if r.Items == nil { // left out of the answer: details only
			return nil, &NotYours{Name: p.Name}
		}
		for _, row := range r.Items {
			p.add(row)
		}
		offset += len(r.Items)
		if len(r.Items) == 0 || offset >= r.Total {
			return p, nil
		}
	}
	return p, nil
}

func (p *Playlist) add(row itemRow) {
	it := row.Item
	if it == nil {
		it = row.Track
	}
	if it == nil || (it.Type != "" && it.Type != "track") || strings.TrimSpace(it.Name) == "" {
		p.Skipped++
		return
	}
	t := Track{Title: strings.TrimSpace(it.Name), Album: strings.TrimSpace(it.Album.Name)}
	for _, a := range it.Artists {
		if n := strings.TrimSpace(a.Name); n != "" {
			t.Artists = append(t.Artists, n)
		}
	}
	p.Tracks = append(p.Tracks, t)
}
