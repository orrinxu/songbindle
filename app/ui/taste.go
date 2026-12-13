package ui

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/zanidnik-lgtm/songbindle/internal/lastfm"
	"github.com/zanidnik-lgtm/songbindle/internal/manual"
	"github.com/zanidnik-lgtm/songbindle/internal/plan"
	"github.com/zanidnik-lgtm/songbindle/internal/taste"
)

// Thin bindings for the "From your taste" screen. Parsing, matching and the
// engines live in internal/taste and internal/lastfm. Last.fm is their only
// network use, and only artist names are sent. spotify.go reads playlist links.

// TasteParseText reads a pasted tracklist.
func (a *App) TasteParseText(name, text string) taste.Parsed { return taste.ParseText(name, text) }

// TasteParseCSV reads the text of an Exportify or YouTube Music Takeout CSV.
func (a *App) TasteParseCSV(name, text string) (taste.Parsed, error) {
	return taste.ParseCSV(name, []byte(text))
}

func (a *App) index(root string) (*taste.Index, error) {
	c, err := a.scan(root, false)
	if err != nil {
		return nil, err
	}
	return taste.NewIndex(c.tracks), nil
}

// TasteStats says how much of each seed is in the library at root.
func (a *App) TasteStats(root string, seeds []taste.Seed) ([]taste.Stat, error) {
	ix, err := a.index(root)
	if err != nil {
		return nil, err
	}
	return taste.Stats(ix, seeds), nil
}

// SuggestResult is what the taste engines produced.
type SuggestResult struct {
	Engine    string           `json:"engine"`
	Proposals []taste.Proposal `json:"proposals"`
	Requests  int              `json:"requests"` // network requests made (0 for offline or all cached)
}

// lastfmClient builds the client from the saved key. Environment overrides are
// for tests and demos only (a local fake server, a throwaway cache folder).
func (a *App) lastfmClient() (*lastfm.Client, error) {
	st, err := a.cfg.LoadSettings()
	if err != nil {
		return nil, err
	}
	c := &lastfm.Client{Key: st.LastFMKey, BaseURL: os.Getenv("SONGBINDLE_LASTFM_URL")}
	if dir := os.Getenv("SONGBINDLE_CACHE_DIR"); dir != "" {
		c.CacheDir = filepath.Join(dir, "lastfm")
	} else if d, err := os.UserCacheDir(); err == nil {
		c.CacheDir = filepath.Join(d, "Songbindle", "lastfm")
	}
	return c, nil
}

// TasteSuggest builds suggested playlists. engine is "offline" (nothing leaves
// the computer) or "lastfm" (artist names go to Last.fm, with the person's key).
func (a *App) TasteSuggest(root string, seeds []taste.Seed, engine string, useTags bool) (SuggestResult, error) {
	ix, err := a.index(root)
	if err != nil {
		return SuggestResult{}, err
	}
	switch engine {
	case "offline":
		return SuggestResult{Engine: engine, Proposals: nonNil(taste.Offline(ix, seeds))}, nil
	case "lastfm":
		cl, err := a.lastfmClient()
		if err != nil {
			return SuggestResult{}, err
		}
		if strings.TrimSpace(cl.Key) == "" {
			return SuggestResult{}, lastfm.ErrNoKey
		}
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
		defer cancel()
		ps, err := taste.LastFM(ctx, cl, ix, seeds, taste.LastFMOptions{UseTags: useTags})
		if err != nil {
			if errors.Is(err, lastfm.ErrOffline) {
				return SuggestResult{}, fmt.Errorf("%w. The Offline engine works without internet", err)
			}
			return SuggestResult{}, err
		}
		return SuggestResult{Engine: engine, Proposals: nonNil(ps), Requests: cl.Requests}, nil
	}
	return SuggestResult{}, fmt.Errorf("unknown engine %q", engine)
}

func nonNil(p []taste.Proposal) []taste.Proposal {
	if p == nil {
		return []taste.Proposal{}
	}
	return p
}

// SendItem is a proposal the person chose to keep.
type SendItem struct {
	Name  string   `json:"name"`
	Paths []string `json:"paths"`
}

// TasteSend saves chosen proposals as manual playlists (origin "taste") on the
// storage at root, so they go through the write review like every other
// playlist. A taste playlist of the same name is replaced; any other name
// clash gets a number. It returns the names it saved.
func (a *App) TasteSend(root string, items []SendItem) ([]string, error) {
	c, err := a.scan(root, false)
	if err != nil {
		return nil, err
	}
	known := map[string]string{}
	for _, t := range c.tracks {
		known[strings.ToLower(t.Path)] = t.Path
	}
	key := a.storageKey(root)
	smart := a.smartNames()
	a.mu.Lock()
	defer a.mu.Unlock()
	st := a.mstore()
	f, err := st.Load()
	if err != nil {
		return nil, err
	}
	var saved []string
	for _, it := range items {
		var paths []string
		for _, p := range it.Paths {
			r, ok := known[strings.ToLower(p)]
			if !ok {
				return nil, fmt.Errorf("%s is not on this storage", p)
			}
			paths = append(paths, r)
		}
		if len(paths) > manual.Max {
			paths = paths[:manual.Max]
		}
		name := strings.TrimSpace(it.Name)
		var pl *manual.Playlist
		for i := range f.Playlists {
			p := &f.Playlists[i]
			if p.Storage == key && p.Origin == "taste" && strings.EqualFold(p.Name, name) {
				pl = p
				pl.Entries = nil
				pl.Off = false // chosen again just now
			}
		}
		if pl == nil {
			use := name
			for n := 2; f.CheckName(use, "", smart) != nil && n < 100; n++ {
				use = fmt.Sprintf("%s (%d)", name, n)
			}
			if pl, err = f.Create(use, key, "taste", smart); err != nil {
				return nil, err
			}
		}
		if _, _, err := pl.Add(-1, paths); err != nil {
			return nil, err
		}
		saved = append(saved, pl.Name)
	}
	if err := st.Save(f); err != nil {
		return nil, err
	}
	return saved, nil
}

// TasteWritten says what TasteWrite did with each playlist, by name.
type TasteWritten struct {
	Written  []string `json:"written"`  // new on the player
	Replaced []string `json:"replaced"` // Songbindle's own earlier file, now changed
	Same     []string `json:"same"`     // already on the player, identical
	Refused  []string `json:"refused"`  // the player has a playlist of that name that Songbindle did not write
}

// TasteWrite saves the chosen proposals like TasteSend and writes them to the
// player at once. Only these playlists are written: anything else that waits
// for the write review keeps waiting. The rules of the review hold: a file
// Songbindle did not write is never replaced.
func (a *App) TasteWrite(root string, items []SendItem) (TasteWritten, error) {
	res := TasteWritten{Written: []string{}, Replaced: []string{}, Same: []string{}, Refused: []string{}}
	if len(items) == 0 {
		return res, errors.New("choose at least one playlist")
	}
	if err := a.writeBlocked(root); err != nil {
		return res, err
	}
	names, err := a.TasteSend(root, items)
	if err != nil {
		return res, err
	}
	p, err := a.ReviewPlan(root)
	if err != nil {
		return res, err
	}
	p.Items = slices.DeleteFunc(p.Items, func(it plan.Item) bool {
		return it.Kind != "taste" || !slices.Contains(names, it.Name)
	})
	if _, err := a.WritePlan(p.ID); err != nil {
		return res, err
	}
	for _, it := range p.Items {
		switch it.Status {
		case plan.New:
			res.Written = append(res.Written, it.Name)
		case plan.Updated:
			res.Replaced = append(res.Replaced, it.Name)
		case plan.Unchanged:
			res.Same = append(res.Same, it.Name)
		default:
			res.Refused = append(res.Refused, it.Name)
		}
	}
	return res, nil
}
