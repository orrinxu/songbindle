package navidrome

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/zanidnik-lgtm/songbindle/internal/fold"
	"github.com/zanidnik-lgtm/songbindle/internal/scrobble"
)

// Scrobbles: the player's .scrobbler.log (see internal/scrobble) is matched
// song by song against the server, and each listened play is recorded with
// the Subsonic scrobble call at the time it was played. Navidrome does not
// drop repeats, so Songbindle remembers which plays it has sent (SentLog) and
// never sends one twice, even when the log is not archived afterwards.

// SentLog remembers the plays already sent to a server.
type SentLog struct {
	Server string          `json:"server"`
	Sent   map[string]bool `json:"sent"` // PlayKey -> true
}

// PlayKey identifies one play in a log.
func PlayKey(p scrobble.Play) string {
	return strconv.FormatInt(p.Timestamp, 10) + "|" + fold.String(p.Artist) + "|" + fold.String(p.Title)
}

// LoadSentLog reads the record at path; a missing file, or one for another
// server, is empty.
func LoadSentLog(path, server string) (*SentLog, error) {
	l := &SentLog{Server: server, Sent: map[string]bool{}}
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return l, nil
	}
	if err != nil {
		return nil, err
	}
	var got SentLog
	if err := json.Unmarshal(data, &got); err != nil {
		return l, nil // a damaged record is started again: at worst a play is sent twice
	}
	if got.Server != server || got.Sent == nil {
		return l, nil
	}
	return &got, nil
}

// Save writes the record atomically.
func (l *SentLog) Save(path string) error {
	data, err := json.Marshal(l)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// ScrobbleResult is what SendPlays did.
type ScrobbleResult struct {
	Plays     int      `json:"plays"`     // listened plays in the log
	Already   int      `json:"already"`   // sent before: skipped
	Sent      int      `json:"sent"`      // recorded on the server now
	Unmatched int      `json:"unmatched"` // no song on the server matched
	Failed    int      `json:"failed"`
	Examples  []string `json:"examples,omitempty"` // a few unmatched or failed plays
	Cancelled bool     `json:"cancelled"`
}

// Matcher finds the server's song for a play. It looks in the mirror's
// manifest first (songs Songbindle downloaded), then searches the server.
type Matcher struct {
	C        *Client
	Manifest *Manifest
	cache    map[string]string
}

func playMatch(p scrobble.Play, title, artist, album string) int {
	if !fold.Equal(p.Title, title) {
		return 0
	}
	score := 1
	if fold.Equal(p.Artist, artist) || fold.Contains(artist, p.Artist) || fold.Contains(p.Artist, artist) {
		score += 2
	}
	if p.Album != "" && fold.Equal(p.Album, album) {
		score++
	}
	return score
}

// Find returns the song id for p, or "" when nothing matches well enough
// (the title must match, and the artist too).
func (mt *Matcher) Find(ctx context.Context, p scrobble.Play) (string, error) {
	if mt.cache == nil {
		mt.cache = map[string]string{}
	}
	key := fold.String(p.Artist) + "|" + fold.String(p.Album) + "|" + fold.String(p.Title)
	if id, ok := mt.cache[key]; ok {
		return id, nil
	}
	best, bestScore := "", 2
	if mt.Manifest != nil {
		for id, e := range mt.Manifest.Songs {
			if s := playMatch(p, e.Title, e.Artist, e.Album); s > bestScore {
				best, bestScore = id, s
			}
		}
	}
	if best == "" {
		songs, err := mt.C.SearchSongs(ctx, strings.TrimSpace(p.Artist+" "+p.Title), 20)
		if err != nil {
			return "", err
		}
		if len(songs) == 0 { // full text search can miss with the artist; try the title alone
			if songs, err = mt.C.SearchSongs(ctx, p.Title, 50); err != nil {
				return "", err
			}
		}
		for _, s := range songs {
			if sc := playMatch(p, s.Title, s.Artist, s.Album); sc > bestScore {
				best, bestScore = s.ID, sc
			}
		}
	}
	mt.cache[key] = best
	return best, nil
}

// SendPlays records each play in plays that sent has not seen, and marks it
// sent. save is called every so often and at the end, so a cancelled or failed
// run never sends the same play twice next time.
func (c *Client) SendPlays(ctx context.Context, plays []scrobble.Play, m *Manifest, sent *SentLog, save func() error, report func(done, total int)) (ScrobbleResult, error) {
	res := ScrobbleResult{Plays: len(plays)}
	mt := &Matcher{C: c, Manifest: m}
	var todo []scrobble.Play
	for _, p := range plays {
		if sent.Sent[PlayKey(p)] {
			res.Already++
			continue
		}
		todo = append(todo, p)
	}
	var firstErr error
	for i, p := range todo {
		if ctx.Err() != nil {
			res.Cancelled = true
			break
		}
		if report != nil {
			report(i, len(todo))
		}
		id, err := mt.Find(ctx, p)
		if err == nil && id == "" {
			res.Unmatched++
			if len(res.Examples) < 5 {
				res.Examples = append(res.Examples, p.Artist+" - "+p.Title+": not found on the server")
			}
			continue
		}
		if err == nil {
			err = c.Scrobble(ctx, id, time.Unix(p.Timestamp, 0))
		}
		if err != nil {
			if ctx.Err() != nil {
				res.Cancelled = true
				break
			}
			var ae *APIError
			if errors.As(err, &ae) && ae.Code == 40 {
				firstErr = err // the account stopped working: no point going on
				break
			}
			res.Failed++
			if len(res.Examples) < 5 {
				res.Examples = append(res.Examples, fmt.Sprintf("%s - %s: %v", p.Artist, p.Title, err))
			}
			continue
		}
		res.Sent++
		sent.Sent[PlayKey(p)] = true
		if res.Sent%20 == 0 && save != nil {
			if err := save(); err != nil {
				return res, err
			}
		}
	}
	if save != nil {
		if err := save(); err != nil && firstErr == nil {
			firstErr = err
		}
	}
	if report != nil {
		report(len(todo), len(todo))
	}
	return res, firstErr
}
