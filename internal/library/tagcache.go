package library

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// TagCache remembers the tags of audio files by path, size and modification
// time, so a library read again only opens the files that are new or changed.
// It holds only tags, never audio. A nil *TagCache reads every file.
type TagCache struct {
	path    string
	mu      sync.Mutex
	entries map[string]cacheEntry
	seen    map[string]bool
	dirty   bool
}

type cacheEntry struct {
	Size  int64  `json:"s"`
	Mod   int64  `json:"m"` // unix nanoseconds
	Title string `json:"t,omitempty"`
	Art   string `json:"a,omitempty"`
	Alb   string `json:"l,omitempty"`
	AA    string `json:"aa,omitempty"`
	Genre string `json:"g,omitempty"`
	Year  int    `json:"y,omitempty"`
	No    int    `json:"n,omitempty"`
	Disc  int    `json:"d,omitempty"`
	Tag   bool   `json:"k,omitempty"` // tags were read
	Err   string `json:"e,omitempty"` // why they could not be
}

// OpenTagCache loads the cache saved at path. A missing or damaged file
// starts an empty cache: it is only ever a shortcut.
func OpenTagCache(path string) *TagCache {
	c := &TagCache{path: path, entries: map[string]cacheEntry{}, seen: map[string]bool{}}
	if b, err := os.ReadFile(path); err == nil {
		var m map[string]cacheEntry
		if json.Unmarshal(b, &m) == nil && m != nil {
			c.entries = m
		}
	}
	return c
}

// Read returns the tags of the file at p, from the cache when its size and
// modification time match, otherwise from the file (and remembers them).
func (c *TagCache) Read(p string, size int64, mod time.Time) (Track, error) {
	if c == nil {
		return readTrack(p)
	}
	key := filepath.Clean(p)
	c.mu.Lock()
	e, ok := c.entries[key]
	c.seen[key] = true
	c.mu.Unlock()
	if ok && e.Size == size && e.Mod == mod.UnixNano() {
		t := Track{Size: size, Added: mod, Title: e.Title, Artist: e.Art, Album: e.Alb, AlbumArtist: e.AA,
			Genre: e.Genre, Year: e.Year, TrackNo: e.No, DiscNo: e.Disc, Tagged: e.Tag}
		if t.Title == "" {
			base := filepath.Base(p)
			t.Title = strings.TrimSuffix(base, filepath.Ext(base))
		}
		if e.Err != "" {
			return t, errors.New(e.Err)
		}
		return t, nil
	}
	t, err := readTrack(p)
	if t.Size != size || !t.Added.Equal(mod) {
		return t, err // changed while being read: do not remember it
	}
	e = cacheEntry{Size: size, Mod: mod.UnixNano(), Title: t.Title, Art: t.Artist, Alb: t.Album, AA: t.AlbumArtist,
		Genre: t.Genre, Year: t.Year, No: t.TrackNo, Disc: t.DiscNo, Tag: t.Tagged}
	if err != nil {
		e.Err = err.Error()
	}
	c.mu.Lock()
	c.entries[key] = e
	c.dirty = true
	c.mu.Unlock()
	return t, err
}

// Save writes the cache. Files under any of roots that were not read since the
// last Save are forgotten first: they are gone.
func (c *TagCache) Save(roots ...string) error {
	if c == nil {
		return nil
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	for _, r := range roots {
		pre := filepath.Clean(r) + string(filepath.Separator)
		for k := range c.entries {
			if strings.HasPrefix(k, pre) && !c.seen[k] {
				delete(c.entries, k)
				c.dirty = true
			}
		}
		for k := range c.seen {
			if strings.HasPrefix(k, pre) {
				delete(c.seen, k)
			}
		}
	}
	if !c.dirty {
		return nil
	}
	b, err := json.Marshal(c.entries)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(c.path), 0o755); err != nil {
		return err
	}
	tmp := c.path + ".tmp"
	if err := os.WriteFile(tmp, b, 0o644); err != nil {
		return err
	}
	if err := os.Rename(tmp, c.path); err != nil {
		os.Remove(tmp)
		return err
	}
	c.dirty = false
	return nil
}
