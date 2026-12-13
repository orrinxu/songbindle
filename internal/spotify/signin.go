package spotify

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"
)

// RedirectURI is what the person registers in their Spotify dashboard. Spotify
// sends the browser back to it after the sign-in; it is this computer only.
const (
	redirectPort = "43821"
	redirectPath = "/callback"
	RedirectURI  = "http://127.0.0.1:" + redirectPort + redirectPath
)

// Scopes are read-only and about playlists, nothing else.
const Scopes = "playlist-read-private playlist-read-collaborative"

var (
	ErrDenied   = errors.New("the sign-in was not approved on the Spotify page")
	ErrTimeout  = errors.New("the Spotify sign-in was not finished in time: press Connect Spotify again")
	ErrExchange = errors.New("Spotify did not accept the sign-in: check that the client ID is right and that " + RedirectURI + " is a redirect URI of your Spotify app")
)

func random() (string, error) {
	b := make([]byte, 48)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(b), nil
}

// SignIn opens Spotify's approval page with open, waits for the browser to come
// back, and returns the refresh token. Cancel ctx to give up.
func (c *Client) SignIn(ctx context.Context, open func(url string)) (string, error) {
	if c.ClientID == "" {
		return "", ErrNoClient
	}
	ln, err := net.Listen("tcp", "127.0.0.1:"+redirectPort)
	if err != nil { // taken: with PKCE, Spotify accepts any port on this address
		if ln, err = net.Listen("tcp", "127.0.0.1:0"); err != nil {
			return "", errors.New("could not open a local address for the Spotify sign-in")
		}
	}
	redirect := "http://" + ln.Addr().String() + redirectPath
	verifier, err := random()
	if err != nil {
		ln.Close()
		return "", err
	}
	state, err := random()
	if err != nil {
		ln.Close()
		return "", err
	}

	type answer struct {
		code string
		err  error
	}
	got := make(chan answer, 1)
	mux := http.NewServeMux()
	mux.HandleFunc(redirectPath, func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Referrer-Policy", "no-referrer")
		if r.Method != http.MethodGet || subtle.ConstantTimeCompare([]byte(q.Get("state")), []byte(state)) != 1 {
			w.WriteHeader(http.StatusBadRequest) // not the sign-in that is waiting: keep waiting
			io.WriteString(w, page("This is not the sign-in Songbindle is waiting for."))
			return
		}
		a := answer{code: q.Get("code")}
		text := "Spotify sent you back to Songbindle. You can close this tab."
		if a.code == "" {
			a.err = ErrDenied
			text = "The sign-in was not approved. You can close this tab."
		}
		io.WriteString(w, page(text))
		select {
		case got <- a:
		default:
		}
	})
	srv := &http.Server{Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	go srv.Serve(ln)
	defer func() {
		end, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		if srv.Shutdown(end) != nil { // lets the page above finish loading
			srv.Close()
		}
	}()

	sum := sha256.Sum256([]byte(verifier))
	open(or(c.AuthURL, DefaultAuthURL) + "authorize?" + url.Values{
		"client_id":             {c.ClientID},
		"response_type":         {"code"},
		"redirect_uri":          {redirect},
		"scope":                 {Scopes},
		"state":                 {state},
		"code_challenge_method": {"S256"},
		"code_challenge":        {base64.RawURLEncoding.EncodeToString(sum[:])},
	}.Encode())

	var a answer
	select {
	case a = <-got:
	case <-ctx.Done():
		if errors.Is(ctx.Err(), context.DeadlineExceeded) {
			return "", ErrTimeout
		}
		return "", ctx.Err()
	}
	if a.err != nil {
		return "", a.err
	}
	err = c.token(ctx, url.Values{
		"grant_type":    {"authorization_code"},
		"code":          {a.code},
		"redirect_uri":  {redirect},
		"client_id":     {c.ClientID},
		"code_verifier": {verifier},
	})
	if errors.Is(err, ErrSignIn) || (err == nil && c.Refresh == "") {
		return "", ErrExchange
	}
	return c.Refresh, err
}

func page(text string) string {
	return `<!DOCTYPE html><html lang="en"><meta charset="utf-8"><title>Songbindle</title>` +
		`<body style="font:17px/1.5 system-ui,sans-serif;margin:15vh auto;max-width:32em;padding:0 1em"><h1 style="font-size:1.4em">Songbindle</h1><p>` + text + `</p></body></html>`
}

// renew gets a new access token from the refresh token.
func (c *Client) renew(ctx context.Context) error {
	if c.ClientID == "" {
		return ErrNoClient
	}
	if c.Refresh == "" {
		return ErrSignIn
	}
	old := c.Refresh
	if err := c.token(ctx, url.Values{"grant_type": {"refresh_token"}, "refresh_token": {old}, "client_id": {c.ClientID}}); err != nil {
		return err
	}
	if c.Refresh != old && c.SaveRefresh != nil {
		return c.SaveRefresh(c.Refresh)
	}
	return nil
}

// token asks for tokens and keeps them in the client. A refused sign-in is ErrSignIn.
func (c *Client) token(ctx context.Context, form url.Values) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, or(c.AuthURL, DefaultAuthURL)+"api/token", strings.NewReader(form.Encode()))
	if err != nil {
		return errUnread
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	code, _, body, err := c.do(req)
	if err != nil {
		return err
	}
	switch {
	case code == http.StatusTooManyRequests:
		return ErrRate
	case code >= 500:
		return ErrOffline
	case code != http.StatusOK:
		return ErrSignIn
	}
	var t struct {
		Access  string `json:"access_token"`
		Refresh string `json:"refresh_token"`
		Expires int    `json:"expires_in"`
	}
	if json.Unmarshal(body, &t) != nil || t.Access == "" {
		return errUnread
	}
	c.access = t.Access
	c.expires = time.Now().Add(time.Duration(t.Expires)*time.Second - time.Minute)
	if t.Refresh != "" {
		c.Refresh = t.Refresh
	}
	return nil
}
