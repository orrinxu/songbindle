package config

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/zanidnik-lgtm/songbindle/internal/rules"
)

// Settings are the window's own preferences. They live in settings.json, next
// to rules.json but never inside it: the rules file is meant to be shared and
// read by the command-line tool, and settings hold a private Last.fm key.
type Settings struct {
	DeviceColor string `json:"deviceColor"`         // black, blue, red, green or white
	DeviceModel string `json:"deviceModel"`         // auto, a55 or zx: which drawing to show
	LastFMKey   string `json:"lastfmKey,omitempty"` // the person's own Last.fm API key
	// Scrobble upload (the one feature that needs more than the key): the API's
	// shared secret and the session key that "Connect Last.fm" obtains. Both are
	// private, never sent to the page and never shared with rules.json.
	LastFMSecret  string `json:"lastfmSecret,omitempty"`
	LastFMSession string `json:"lastfmSession,omitempty"`
	LastFMUser    string `json:"lastfmUser,omitempty"`

	// Spotify playlist links: the client ID of the person's own Spotify app, and
	// the refresh token "Connect Spotify" obtains. There is no client secret. The
	// token is private: never sent to the page.
	SpotifyClientID string `json:"spotifyClientId,omitempty"`
	SpotifyRefresh  string `json:"spotifyRefresh,omitempty"`

	// LibraryFolders are the PC folders "Sync music" copies from. Each one is
	// mirrored under MUSIC/ on the player.
	LibraryFolders []string `json:"libraryFolders,omitempty"`
	// OnlineLookups lets "Lyrics & art" ask LRCLIB, MusicBrainz and the Cover
	// Art Archive. Off until the person turns it on: nothing leaves the
	// computer before that.
	OnlineLookups bool `json:"onlineLookups,omitempty"`

	// Onboarded is true once the first-run wizard has been finished or skipped.
	// A settings file written before the field existed counts as onboarded when
	// it already has library folders or a Last.fm key (see LoadSettings).
	Onboarded bool `json:"onboarded"`
	// SyncRemove and SyncArt are the starting choices on the Sync music screen:
	// remove from the player what is gone from the PC (off), copy cover art (on).
	SyncRemove bool `json:"syncRemove"`
	SyncArt    bool `json:"syncArt"`
	// EmbedArt: when Sync music copies a track whose album has a cover, put the
	// cover INSIDE the copy on the player (the A55 shows only embedded art; a
	// user report, not Sony's word). On by default; the PC original is never touched.
	EmbedArt bool `json:"embedArt"`

	// Navidrome: the person's own music server. The password is private: never
	// sent to the page; each request to the server sends a salted token instead.
	// NavidromeDir is the folder on this computer that downloads go into; it is
	// also one of the LibraryFolders, so Sync copies it to the player.
	// NavidromeURL is the address at home (the local network); NavidromeRemoteURL
	// the one used away from home (for example the server's Tailscale address).
	// Either may be empty. Songbindle tries the home address first.
	NavidromeURL       string `json:"navidromeUrl,omitempty"`
	NavidromeRemoteURL string `json:"navidromeRemoteUrl,omitempty"`
	NavidromeUser      string `json:"navidromeUser,omitempty"`
	NavidromePassword  string `json:"navidromePassword,omitempty"`
	NavidromeDir       string `json:"navidromeDir,omitempty"`
	// NavidromeCleanup removes a downloaded song from the computer once a Send
	// has put it on the player (and Songbindle's record on the player confirms it).
	NavidromeCleanup bool `json:"navidromeCleanup,omitempty"`
}

// Colours the device drawing offers (Sony's names are not used).
var Colours = []string{"black", "blue", "red", "green", "white"}

// DefaultSettings are used until something is saved.
func DefaultSettings() Settings {
	return Settings{DeviceColor: "black", DeviceModel: "auto", SyncArt: true, EmbedArt: true}
}

// SettingsPath is where settings.json lives.
func (s Store) SettingsPath() string { return filepath.Join(s.Dir, "settings.json") }

// Validate normalises and checks a settings value.
func (st *Settings) Validate() error {
	if st.DeviceColor == "" {
		st.DeviceColor = "black"
	}
	if st.DeviceModel == "" {
		st.DeviceModel = "auto"
	}
	ok := false
	for _, c := range Colours {
		ok = ok || c == st.DeviceColor
	}
	if !ok {
		return fmt.Errorf("unknown colour %q", st.DeviceColor)
	}
	switch st.DeviceModel {
	case "auto", "a55", "zx":
	default:
		return fmt.Errorf("unknown device model %q", st.DeviceModel)
	}
	st.LibraryFolders = CleanFolders(st.LibraryFolders)
	st.LastFMKey = strings.TrimSpace(st.LastFMKey)
	st.LastFMSecret = strings.TrimSpace(st.LastFMSecret)
	if strings.ContainsAny(st.LastFMSecret, " \t\r\n&=?#/") {
		return errors.New("the Last.fm shared secret has characters a secret never has: copy just the 32-character secret")
	}
	if strings.ContainsAny(st.LastFMKey, " \t\r\n&=?#/") {
		return errors.New("the Last.fm key has characters a key never has: copy just the 32-character key")
	}
	st.SpotifyClientID = strings.TrimSpace(st.SpotifyClientID)
	if strings.ContainsAny(st.SpotifyClientID, " \t\r\n&=?#/:") {
		return errors.New("the Spotify client ID has characters an ID never has: copy just the 32-character Client ID")
	}
	if st.SpotifyClientID == "" {
		st.SpotifyRefresh = "" // a sign-in belongs to the app it was made with
	}
	st.NavidromeURL = strings.TrimSpace(st.NavidromeURL)
	st.NavidromeRemoteURL = strings.TrimSpace(st.NavidromeRemoteURL)
	st.NavidromeUser = strings.TrimSpace(st.NavidromeUser)
	st.NavidromeDir = strings.TrimSpace(st.NavidromeDir)
	return nil
}

// CleanFolders trims and cleans folder paths and drops empty and repeated ones
// (compared without regard to case, as Windows paths are). A folder that does
// not exist is kept: an unplugged disk must not make settings.json unreadable.
func CleanFolders(in []string) []string {
	var out []string
	seen := map[string]bool{}
	for _, f := range in {
		f = strings.TrimSpace(f)
		if f == "" {
			continue
		}
		f = filepath.Clean(f)
		if k := strings.ToLower(f); !seen[k] {
			seen[k] = true
			out = append(out, f)
		}
	}
	return out
}

// LoadSettings reads settings.json; a missing file gives the defaults.
func (s Store) LoadSettings() (Settings, error) {
	st := DefaultSettings()
	data, err := os.ReadFile(s.SettingsPath())
	if errors.Is(err, os.ErrNotExist) {
		return st, nil
	}
	if err != nil {
		return st, err
	}
	if err := json.Unmarshal(data, &st); err != nil {
		return DefaultSettings(), fmt.Errorf("settings.json: %w", err)
	}
	if err := st.Validate(); err != nil {
		return DefaultSettings(), fmt.Errorf("settings.json: %w", err)
	}
	var seen map[string]json.RawMessage
	if json.Unmarshal(data, &seen) == nil {
		if _, ok := seen["onboarded"]; !ok { // saved by an older version: only a used app skips the wizard
			st.Onboarded = len(st.LibraryFolders) > 0 || st.LastFMKey != ""
		}
	}
	return st, nil
}

// SaveSettings validates and writes settings.json (readable by the owner only,
// because it can hold a key).
func (s Store) SaveSettings(st Settings) error {
	if err := st.Validate(); err != nil {
		return err
	}
	data, err := json.MarshalIndent(st, "", "  ")
	if err != nil {
		return err
	}
	return s.writeAtomic(s.SettingsPath(), append(data, '\n'), 0o600)
}

func (s Store) writeAtomic(path string, data []byte, perm os.FileMode) error {
	if err := os.MkdirAll(s.Dir, 0o755); err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, perm); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// SetPlaylists replaces only the smart-playlist rules in rules.json. The style
// the probe chose and the playlist folder are read from disk and kept, so a
// window that loaded its copy before the probe ran cannot wipe them.
func (s Store) SetPlaylists(pls []rules.Rule) error {
	f, err := s.Load()
	if err != nil {
		return err
	}
	f.Playlists = pls
	return s.Save(f)
}
