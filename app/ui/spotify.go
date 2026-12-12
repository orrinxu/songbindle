package ui

import (
	"context"
	"errors"
	"fmt"
	"os"
	"strings"
	"time"

	"github.com/zanidnik-lgtm/listwright/internal/config"
	"github.com/zanidnik-lgtm/listwright/internal/spotify"
	"github.com/zanidnik-lgtm/listwright/internal/taste"
)

// Thin bindings for Spotify playlist links. The person registers a Spotify app
// of their own, saves its client ID in Settings and signs in through the
// browser. Spotify is told which playlist to read and nothing about the library.
// The songs stay in the page's memory as a seed; they are never saved.

// spotifyClient builds the client from the saved ID and sign-in. Environment
// overrides are for tests and demos only (a local fake server).
func (a *App) spotifyClient() (*spotify.Client, error) {
	st, err := a.cfg.LoadSettings()
	if err != nil {
		return nil, err
	}
	if st.SpotifyClientID == "" {
		return nil, spotify.ErrNoClient
	}
	c := &spotify.Client{ClientID: st.SpotifyClientID, Refresh: st.SpotifyRefresh,
		APIURL: os.Getenv("LISTWRIGHT_SPOTIFY_URL"), AuthURL: os.Getenv("LISTWRIGHT_SPOTIFY_AUTH_URL")}
	c.SaveRefresh = func(token string) error { return a.saveSpotify(c.ClientID, token) }
	return c, nil
}

// saveSpotify keeps (or, with "", forgets) the sign-in made with client ID id.
// It does nothing when the person has changed or removed the ID meanwhile.
func (a *App) saveSpotify(id, token string) error {
	_, err := a.editLibraries(func(st *config.Settings) error {
		if st.SpotifyClientID == id {
			st.SpotifyRefresh = token
		}
		return nil
	})
	return err
}

// SpotifyConnect opens Spotify's approval page in the browser and waits until
// the person has approved there, SpotifyCancel is called, or five minutes pass.
func (a *App) SpotifyConnect() (SettingsView, error) {
	c, err := a.spotifyClient()
	if err != nil {
		return SettingsView{}, err
	}
	if a.OpenURL == nil {
		return SettingsView{}, errors.New("cannot open a browser here")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()
	a.mu.Lock()
	if a.spotifyCancel != nil {
		a.spotifyCancel() // only the latest sign-in waits
	}
	a.spotifyCancel = cancel
	a.mu.Unlock()
	token, err := c.SignIn(ctx, a.OpenURL)
	if errors.Is(err, context.Canceled) {
		return a.Settings() // given up: nothing changed
	}
	if err != nil {
		return SettingsView{}, err
	}
	if err := a.saveSpotify(c.ClientID, token); err != nil {
		return SettingsView{}, err
	}
	return a.Settings()
}

// SpotifyCancel gives up a sign-in that is waiting for the browser.
func (a *App) SpotifyCancel() {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.spotifyCancel != nil {
		a.spotifyCancel()
		a.spotifyCancel = nil
	}
}

// SpotifyDisconnect forgets the sign-in (the client ID stays).
func (a *App) SpotifyDisconnect() (SettingsView, error) {
	return a.editLibraries(func(st *config.Settings) error {
		st.SpotifyRefresh = ""
		return nil
	})
}

// TasteSpotify reads one of the person's own Spotify playlists as a seed.
func (a *App) TasteSpotify(id string) (taste.Parsed, error) {
	a.spotifyMu.Lock()
	defer a.spotifyMu.Unlock()
	c, err := a.spotifyClient()
	if err != nil {
		return taste.Parsed{}, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel()
	pl, err := c.Playlist(ctx, id)
	if err != nil {
		if errors.Is(err, spotify.ErrSignIn) && c.Refresh != "" {
			a.saveSpotify(c.ClientID, "") // withdrawn or run out: Settings should say so
		}
		return taste.Parsed{}, err
	}
	name := pl.Name
	if name == "" {
		name = "Spotify playlist"
	}
	out := taste.Parsed{Playlists: []string{}, Skipped: pl.Skipped}
	if len(pl.Tracks) == 0 {
		out.Message = fmt.Sprintf("“%s” has no songs.", name)
		return out, nil
	}
	seed := &taste.Seed{Name: name, Kind: "spotify", Link: "https://open.spotify.com/playlist/" + pl.ID}
	for _, t := range pl.Tracks {
		seed.Tracks = append(seed.Tracks, taste.SeedTrack{Artist: strings.Join(t.Artists, ", "), Title: t.Title, Album: t.Album})
	}
	out.Seed = seed
	if pl.Skipped > 0 {
		out.Message = fmt.Sprintf("%d line(s) of “%s” were left out: podcast episodes, or songs Spotify no longer has.", pl.Skipped, name)
	}
	return out, nil
}
