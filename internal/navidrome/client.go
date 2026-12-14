// Package navidrome talks to a Navidrome server (or any server that speaks the
// Subsonic API) that the person runs themselves. It browses albums and
// playlists, downloads original files for Songbindle to copy to the player, and
// sends the player's listened plays back as scrobbles.
//
// It is not part of internal/lookup: that package is for public web services,
// and this one only ever talks to the server address the person typed in.
package navidrome

import (
	"context"
	"crypto/md5"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// APIVersion is the Subsonic API version Songbindle asks for. Navidrome
// supports 1.16.1; token authentication needs 1.13.0 or later.
const APIVersion = "1.16.1"

// ClientName is sent as the Subsonic "c" parameter.
const ClientName = "Songbindle"

// Client is one server and one account. The password never leaves the
// computer: each request sends a salted MD5 token instead (Subsonic token auth).
type Client struct {
	BaseURL  string // e.g. https://music.example.com (no /rest)
	User     string
	Password string
	HTTP     *http.Client // nil: a client with a 30 s timeout (downloads use their own context)
	// Salt makes requests reproducible in tests; empty means a fresh random salt.
	Salt string
}

// APIError is a Subsonic error answer.
type APIError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}

func (e *APIError) Error() string {
	switch e.Code {
	case 40:
		return "Navidrome did not accept the user name or password"
	case 41:
		return "this server does not allow token sign-in: check that it is Navidrome or a current Subsonic server"
	case 70:
		return "not found on the Navidrome server: " + e.Message
	}
	return fmt.Sprintf("Navidrome error %d: %s", e.Code, e.Message)
}

// Normalize cleans a server address typed by a person: it adds https:// when no
// scheme is given and drops a trailing / or /rest.
func Normalize(raw string) (string, error) {
	s := strings.TrimSpace(raw)
	if s == "" {
		return "", errors.New("type the address of your Navidrome server")
	}
	if !strings.Contains(s, "://") {
		s = "https://" + s
	}
	u, err := url.Parse(s)
	if err != nil || u.Host == "" || (u.Scheme != "http" && u.Scheme != "https") {
		return "", errors.New("that is not a web address: use something like https://music.example.com")
	}
	u.RawQuery, u.Fragment = "", ""
	u.Path = strings.TrimSuffix(strings.TrimRight(u.Path, "/"), "/rest")
	return strings.TrimRight(u.String(), "/"), nil
}

func (c *Client) http() *http.Client {
	if c.HTTP != nil {
		return c.HTTP
	}
	return &http.Client{Timeout: 30 * time.Second}
}

func randomSalt() string {
	b := make([]byte, 8)
	if _, err := rand.Read(b); err != nil {
		return strconv.FormatInt(time.Now().UnixNano(), 36)
	}
	return hex.EncodeToString(b)
}

// endpoint builds the address of one API call, with authentication.
func (c *Client) endpoint(method string, q url.Values) (string, error) {
	if c.BaseURL == "" || c.User == "" {
		return "", errors.New("connect a Navidrome server in Settings first")
	}
	salt := c.Salt
	if salt == "" {
		salt = randomSalt()
	}
	sum := md5.Sum([]byte(c.Password + salt))
	v := url.Values{}
	for k, vs := range q {
		v[k] = vs
	}
	v.Set("u", c.User)
	v.Set("t", hex.EncodeToString(sum[:]))
	v.Set("s", salt)
	v.Set("v", APIVersion)
	v.Set("c", ClientName)
	v.Set("f", "json")
	return c.BaseURL + "/rest/" + method + "?" + v.Encode(), nil
}

// envelope is the JSON wrapper every Subsonic answer comes in.
type envelope struct {
	Response json.RawMessage `json:"subsonic-response"`
}

type status struct {
	Status string    `json:"status"`
	Error  *APIError `json:"error"`
}

// call makes one API request and decodes the inside of subsonic-response into out.
func (c *Client) call(ctx context.Context, method string, q url.Values, out any) error {
	u, err := c.endpoint(method, q)
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return err
	}
	resp, err := c.http().Do(req)
	if err != nil {
		return fmt.Errorf("could not reach the Navidrome server: %w", scrub(err))
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 64<<20))
	if err != nil {
		return err
	}
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("the Navidrome server answered %s", resp.Status)
	}
	var env envelope
	if err := json.Unmarshal(body, &env); err != nil || len(env.Response) == 0 {
		return errors.New("the server did not answer like a Navidrome (Subsonic) server: check the address")
	}
	var st status
	if err := json.Unmarshal(env.Response, &st); err != nil {
		return err
	}
	if st.Status != "ok" {
		if st.Error != nil {
			return st.Error
		}
		return errors.New("the Navidrome server reported a failure")
	}
	if out == nil {
		return nil
	}
	return json.Unmarshal(env.Response, out)
}

// scrub removes the query string (which carries the token) from URL errors.
func scrub(err error) error {
	var ue *url.Error
	if errors.As(err, &ue) {
		if u, perr := url.Parse(ue.URL); perr == nil {
			u.RawQuery = ""
			return &url.Error{Op: ue.Op, URL: u.String(), Err: ue.Err}
		}
	}
	return err
}

// Ping checks the address and the account.
func (c *Client) Ping(ctx context.Context) (ServerInfo, error) {
	var r struct {
		ServerInfo
	}
	err := c.call(ctx, "ping", nil, &r)
	return r.ServerInfo, err
}

// ServerInfo is what ping says about the server.
type ServerInfo struct {
	Version       string `json:"version"`       // Subsonic API version
	Type          string `json:"type"`          // "navidrome" on Navidrome
	ServerVersion string `json:"serverVersion"` // Navidrome's own version
}

// Song is one track on the server.
type Song struct {
	ID                 string `json:"id"`
	Title              string `json:"title"`
	Album              string `json:"album"`
	AlbumID            string `json:"albumId"`
	Artist             string `json:"artist"`
	DisplayAlbumArtist string `json:"displayAlbumArtist,omitempty"`
	Track              int    `json:"track"`
	DiscNumber         int    `json:"discNumber"`
	Year               int    `json:"year"`
	Duration           int    `json:"duration"` // seconds
	Size               int64  `json:"size"`
	Suffix             string `json:"suffix"`
	ContentType        string `json:"contentType"`
	CoverArt           string `json:"coverArt"`
	Path               string `json:"path"` // the server's path, or a made-up one; not trusted
	MBID               string `json:"musicBrainzId,omitempty"`
}

// AlbumArtistName is the name Songbindle files the song under.
func (s Song) AlbumArtistName() string {
	if s.DisplayAlbumArtist != "" {
		return s.DisplayAlbumArtist
	}
	return s.Artist
}

// Album is one album on the server.
type Album struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Artist    string `json:"artist"`
	ArtistID  string `json:"artistId"`
	SongCount int    `json:"songCount"`
	Duration  int    `json:"duration"`
	Year      int    `json:"year"`
	CoverArt  string `json:"coverArt"`
	PlayCount int    `json:"playCount,omitempty"` // plays by this user (Navidrome)
	Played    string `json:"played,omitempty"`    // when it was last played
	Starred   string `json:"starred,omitempty"`   // when it was starred
	Song      []Song `json:"song,omitempty"`
}

// Playlist is one playlist on the server.
type Playlist struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Owner     string `json:"owner"`
	SongCount int    `json:"songCount"`
	Duration  int    `json:"duration"`
	CoverArt  string `json:"coverArt"`
	Entry     []Song `json:"entry,omitempty"`
}

// Albums lists every album, sorted by name, in pages of 500.
func (c *Client) Albums(ctx context.Context) ([]Album, error) {
	var all []Album
	for offset := 0; ; offset += 500 {
		var r struct {
			AlbumList2 struct {
				Album []Album `json:"album"`
			} `json:"albumList2"`
		}
		q := url.Values{"type": {"alphabeticalByName"}, "size": {"500"}, "offset": {strconv.Itoa(offset)}}
		if err := c.call(ctx, "getAlbumList2", q, &r); err != nil {
			return nil, err
		}
		all = append(all, r.AlbumList2.Album...)
		if len(r.AlbumList2.Album) < 500 || offset > 200000 {
			return all, nil
		}
	}
}

// AlbumLists are the server's ready-made lists, by their Subsonic names.
var AlbumLists = map[string]bool{
	"frequent": true, // most played by this user
	"recent":   true, // played lately
	"newest":   true, // added to the server lately
	"starred":  true,
	"highest":  true, // best rated
	"random":   true,
}

// AlbumList returns one of the server's ready-made album lists, in its order.
func (c *Client) AlbumList(ctx context.Context, kind string, size int) ([]Album, error) {
	if !AlbumLists[kind] {
		return nil, fmt.Errorf("unknown album list %q", kind)
	}
	if size <= 0 || size > 500 {
		size = 500
	}
	var r struct {
		AlbumList2 struct {
			Album []Album `json:"album"`
		} `json:"albumList2"`
	}
	if err := c.call(ctx, "getAlbumList2", url.Values{"type": {kind}, "size": {strconv.Itoa(size)}}, &r); err != nil {
		return nil, err
	}
	if r.AlbumList2.Album == nil {
		return []Album{}, nil
	}
	return r.AlbumList2.Album, nil
}

// Album returns one album with its songs.
func (c *Client) Album(ctx context.Context, id string) (Album, error) {
	var r struct {
		Album Album `json:"album"`
	}
	err := c.call(ctx, "getAlbum", url.Values{"id": {id}}, &r)
	return r.Album, err
}

// Playlists lists the playlists the account can see.
func (c *Client) Playlists(ctx context.Context) ([]Playlist, error) {
	var r struct {
		Playlists struct {
			Playlist []Playlist `json:"playlist"`
		} `json:"playlists"`
	}
	err := c.call(ctx, "getPlaylists", nil, &r)
	return r.Playlists.Playlist, err
}

// Playlist returns one playlist with its songs.
func (c *Client) Playlist(ctx context.Context, id string) (Playlist, error) {
	var r struct {
		Playlist Playlist `json:"playlist"`
	}
	err := c.call(ctx, "getPlaylist", url.Values{"id": {id}}, &r)
	return r.Playlist, err
}

// SearchSongs finds songs matching query (at most count).
func (c *Client) SearchSongs(ctx context.Context, query string, count int) ([]Song, error) {
	var r struct {
		SearchResult3 struct {
			Song []Song `json:"song"`
		} `json:"searchResult3"`
	}
	q := url.Values{"query": {query}, "songCount": {strconv.Itoa(count)}, "albumCount": {"0"}, "artistCount": {"0"}}
	err := c.call(ctx, "search3", q, &r)
	return r.SearchResult3.Song, err
}

// Scrobble records one listened play of the song id at the given time.
func (c *Client) Scrobble(ctx context.Context, id string, at time.Time) error {
	q := url.Values{"id": {id}, "time": {strconv.FormatInt(at.UnixMilli(), 10)}, "submission": {"true"}}
	return c.call(ctx, "scrobble", q, nil)
}

// Download opens the original file of a song. The caller closes the body.
func (c *Client) Download(ctx context.Context, id string) (io.ReadCloser, int64, error) {
	return c.stream(ctx, "download", url.Values{"id": {id}})
}

// CoverArt opens an album's cover, at most size pixels wide (0: original).
func (c *Client) CoverArt(ctx context.Context, id string, size int) (io.ReadCloser, int64, error) {
	q := url.Values{"id": {id}}
	if size > 0 {
		q.Set("size", strconv.Itoa(size))
	}
	return c.stream(ctx, "getCoverArt", q)
}

func (c *Client) stream(ctx context.Context, method string, q url.Values) (io.ReadCloser, int64, error) {
	u, err := c.endpoint(method, q)
	if err != nil {
		return nil, 0, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, 0, err
	}
	hc := *c.http()
	hc.Timeout = 0 // a large file may take long; the context ends it
	resp, err := hc.Do(req)
	if err != nil {
		return nil, 0, fmt.Errorf("could not reach the Navidrome server: %w", scrub(err))
	}
	if resp.StatusCode != http.StatusOK {
		resp.Body.Close()
		return nil, 0, fmt.Errorf("the Navidrome server answered %s", resp.Status)
	}
	// An error comes back as JSON with status 200.
	if ct := resp.Header.Get("Content-Type"); strings.HasPrefix(ct, "application/json") || strings.HasPrefix(ct, "text/xml") {
		defer resp.Body.Close()
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
		var env envelope
		var st status
		if json.Unmarshal(body, &env) == nil && json.Unmarshal(env.Response, &st) == nil && st.Error != nil {
			return nil, 0, st.Error
		}
		return nil, 0, errors.New("the Navidrome server sent no file")
	}
	return resp.Body, resp.ContentLength, nil
}

// CoverURL is the address of a cover image, with a token, for a window to load.
func (c *Client) CoverURL(id string, size int) (string, error) {
	q := url.Values{"id": {id}}
	if size > 0 {
		q.Set("size", strconv.Itoa(size))
	}
	return c.endpoint("getCoverArt", q)
}

// Route is one way to reach the server: at home (the local address) or away
// (for example the server's Tailscale address).
type Route struct {
	Name    string // "home" or "away"
	BaseURL string
	Wait    time.Duration // how long to wait for an answer before trying the next route
}

// ErrUnreachable says no route answered.
var ErrUnreachable = errors.New("could not reach the Navidrome server at any of its addresses")

// Pick tries the routes in order and returns the first one that answers ping.
// A route that answers with an account error ends the search: the address is
// right, the user name or password is not.
func Pick(ctx context.Context, routes []Route, user, password string) (Route, error) {
	var msgs []string
	for _, r := range routes {
		if r.BaseURL == "" {
			continue
		}
		wait := r.Wait
		if wait <= 0 {
			wait = 5 * time.Second
		}
		rctx, cancel := context.WithTimeout(ctx, wait)
		c := &Client{BaseURL: r.BaseURL, User: user, Password: password, HTTP: &http.Client{Timeout: wait}}
		_, err := c.Ping(rctx)
		cancel()
		if err == nil {
			return r, nil
		}
		var ae *APIError
		if errors.As(err, &ae) {
			return r, err
		}
		msgs = append(msgs, r.Name+" ("+r.BaseURL+"): "+err.Error())
		if ctx.Err() != nil {
			break
		}
	}
	if len(msgs) == 0 {
		return Route{}, errors.New("type the address of your Navidrome server")
	}
	return Route{}, fmt.Errorf("%w. %s", ErrUnreachable, strings.Join(msgs, "; "))
}
