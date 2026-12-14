package navidrome

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"unicode/utf8"
)

// The mirror is a folder on the computer that holds the songs downloaded from
// Navidrome, laid out Artist/Album/NN Title.ext. Songbindle adds it to the PC
// library folders, so the usual Music page, review and Send copy it to the
// player (under MUSIC/Artist/Album/...) with all of Sync's safety: nothing is
// written to the player from here.

// ManifestName is the file in the mirror that remembers what was downloaded.
// It starts with a dot, so library scans skip it.
const ManifestName = ".songbindle-navidrome.json"

// partExt ends a file's name while it downloads; it is not an audio extension.
const partExt = ".ndpart"

// Entry is one downloaded song.
type Entry struct {
	Rel    string `json:"rel"` // path in the mirror, forward slashes
	Size   int64  `json:"size"`
	Title  string `json:"title"`
	Artist string `json:"artist"`
	Album  string `json:"album"`
	// Cleaned: the file was removed from the computer after it reached the
	// player (Settings: remove downloads once they are on the player).
	Cleaned bool `json:"cleaned,omitempty"`
}

// SavedPlaylist is a Navidrome playlist whose songs were downloaded.
type SavedPlaylist struct {
	ID    string   `json:"id"`
	Name  string   `json:"name"`
	Songs []string `json:"songs"` // song ids, in order
}

// Manifest is what the mirror holds.
type Manifest struct {
	Server    string                   `json:"server"`
	Songs     map[string]Entry         `json:"songs"` // by song id
	Playlists map[string]SavedPlaylist `json:"playlists"`
}

// LoadManifest reads the mirror's manifest; a missing one is empty.
func LoadManifest(dir string) (*Manifest, error) {
	m := &Manifest{Songs: map[string]Entry{}, Playlists: map[string]SavedPlaylist{}}
	data, err := os.ReadFile(filepath.Join(dir, ManifestName))
	if errors.Is(err, os.ErrNotExist) {
		return m, nil
	}
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(data, m); err != nil {
		return nil, fmt.Errorf("the Navidrome download record in %s is damaged: %w", dir, err)
	}
	if m.Songs == nil {
		m.Songs = map[string]Entry{}
	}
	if m.Playlists == nil {
		m.Playlists = map[string]SavedPlaylist{}
	}
	return m, nil
}

// Save writes the manifest atomically.
func (m *Manifest) Save(dir string) error {
	data, err := json.MarshalIndent(m, "", "  ")
	if err != nil {
		return err
	}
	tmp := filepath.Join(dir, ManifestName+".tmp")
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, filepath.Join(dir, ManifestName))
}

// SafeName makes s usable as one folder or file name on the player's FAT or
// exFAT file system (the rules Sync checks in nameProblem).
func SafeName(s string) string {
	var b strings.Builder
	for _, r := range strings.TrimSpace(s) {
		switch {
		case r < 32, strings.ContainsRune(`<>:"/\|?*`, r):
			b.WriteRune('_')
		default:
			b.WriteRune(r)
		}
	}
	out := strings.TrimRight(b.String(), " .")
	for utf8.RuneCountInString(out) > 120 {
		_, size := utf8.DecodeLastRuneInString(out)
		out = out[:len(out)-size]
	}
	out = strings.TrimRight(out, " .")
	if out == "" || out == "_" {
		return "Unknown"
	}
	return out
}

// RelPath is where a song goes in the mirror: Artist/Album/[D-]NN Title.ext.
func RelPath(s Song) string {
	artist := SafeName(s.AlbumArtistName())
	album := SafeName(s.Album)
	title := s.Title
	if title == "" {
		title = s.ID
	}
	name := title
	if s.Track > 0 {
		name = fmt.Sprintf("%02d %s", s.Track, title)
		if s.DiscNumber > 1 {
			name = fmt.Sprintf("%d-%02d %s", s.DiscNumber, s.Track, title)
		}
	}
	ext := strings.ToLower(strings.TrimPrefix(s.Suffix, "."))
	if ext == "" {
		ext = strings.TrimPrefix(strings.ToLower(path.Ext(s.Path)), ".")
	}
	if ext == "" {
		ext = "mp3"
	}
	return artist + "/" + album + "/" + SafeName(name) + "." + SafeName(ext)
}

// Job is a set of songs to download into the mirror.
type Job struct {
	Dir       string
	Songs     []Song     // in order, repeats allowed (they are dropped)
	Playlists []Playlist // with entries: remembered in the manifest
	Covers    bool       // fetch cover.jpg for album folders that have none
}

// Progress is reported while Run works.
type Progress struct {
	Phase      string `json:"phase"` // "download", "cover" or "done"
	File       string `json:"file"`
	FilesDone  int    `json:"filesDone"`
	FilesTotal int    `json:"filesTotal"`
	BytesDone  int64  `json:"bytesDone"`
	BytesTotal int64  `json:"bytesTotal"`
}

// Result is what Run did.
type Result struct {
	Downloaded int      `json:"downloaded"`
	Present    int      `json:"present"` // already in the mirror
	Sent       int      `json:"sent"`    // already sent to the player and removed from the computer: not downloaded again
	Covers     int      `json:"covers"`
	Failed     int      `json:"failed"`
	Errors     []string `json:"errors,omitempty"` // a few examples
	Cancelled  bool     `json:"cancelled"`
	Playlists  int      `json:"playlists"`
}

// Plan works out which songs still need downloading. It writes nothing. A
// song that was sent to the player and then removed from the computer is not
// downloaded again (sent counts those).
func Plan(m *Manifest, dir string, songs []Song) (todo []Song, present, sent int, bytes int64) {
	seen := map[string]bool{}
	for _, s := range songs {
		if s.ID == "" || seen[s.ID] {
			continue
		}
		seen[s.ID] = true
		if e, ok := m.Songs[s.ID]; ok && e.Cleaned {
			sent++
			continue
		}
		if e, ok := m.Songs[s.ID]; ok {
			if fi, err := os.Stat(filepath.Join(dir, filepath.FromSlash(e.Rel))); err == nil && fi.Mode().IsRegular() && (s.Size <= 0 || fi.Size() == s.Size) {
				present++
				continue
			}
		}
		todo = append(todo, s)
		bytes += s.Size
	}
	return todo, present, sent, bytes
}

// Run downloads the job's songs into the mirror. Each file is written under a
// temporary name and renamed when complete, so a cancelled or failed download
// never leaves a half file that a sync would copy.
func (c *Client) Run(ctx context.Context, j Job, report func(Progress)) (Result, error) {
	var res Result
	if report == nil {
		report = func(Progress) {}
	}
	if err := os.MkdirAll(j.Dir, 0o755); err != nil {
		return res, err
	}
	m, err := LoadManifest(j.Dir)
	if err != nil {
		return res, err
	}
	m.Server = c.BaseURL
	todo, present, sent, total := Plan(m, j.Dir, j.Songs)
	res.Present, res.Sent = present, sent
	taken := map[string]string{} // lower-case rel -> song id
	for id, e := range m.Songs {
		taken[strings.ToLower(e.Rel)] = id
	}
	pr := Progress{Phase: "download", FilesTotal: len(todo), BytesTotal: total}
	saveEvery := 0
	for _, s := range todo {
		if ctx.Err() != nil {
			res.Cancelled = true
			break
		}
		rel := RelPath(s)
		if e, ok := m.Songs[s.ID]; ok {
			rel = e.Rel // re-download to where it was
		} else {
			base := strings.TrimSuffix(rel, path.Ext(rel))
			for n := 2; ; n++ {
				if id, used := taken[strings.ToLower(rel)]; !used || id == s.ID {
					break
				}
				rel = fmt.Sprintf("%s (%d)%s", base, n, path.Ext(rel))
			}
		}
		pr.File = rel
		report(pr)
		n, err := c.fetch(ctx, j.Dir, rel, s.ID, func(b int64) {
			p := pr
			p.BytesDone += b
			report(p)
		})
		pr.BytesDone += n
		pr.FilesDone++
		if err != nil {
			if ctx.Err() != nil {
				res.Cancelled = true
				break
			}
			res.Failed++
			if len(res.Errors) < 5 {
				res.Errors = append(res.Errors, s.Artist+" - "+s.Title+": "+err.Error())
			}
			continue
		}
		res.Downloaded++
		taken[strings.ToLower(rel)] = s.ID
		m.Songs[s.ID] = Entry{Rel: rel, Size: n, Title: s.Title, Artist: s.Artist, Album: s.Album}
		if saveEvery++; saveEvery%25 == 0 {
			_ = m.Save(j.Dir)
		}
	}
	for _, p := range j.Playlists {
		ids := make([]string, 0, len(p.Entry))
		for _, s := range p.Entry {
			ids = append(ids, s.ID)
		}
		m.Playlists[p.ID] = SavedPlaylist{ID: p.ID, Name: p.Name, Songs: ids}
		res.Playlists++
	}
	if err := m.Save(j.Dir); err != nil {
		return res, err
	}
	if j.Covers && !res.Cancelled {
		res.Covers = c.covers(ctx, j, m, report)
	}
	report(Progress{Phase: "done", FilesDone: pr.FilesDone, FilesTotal: pr.FilesTotal, BytesDone: pr.BytesDone, BytesTotal: pr.BytesTotal})
	return res, nil
}

func (c *Client) fetch(ctx context.Context, dir, rel, id string, tick func(int64)) (int64, error) {
	dst := filepath.Join(dir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		return 0, err
	}
	body, _, err := c.Download(ctx, id)
	if err != nil {
		return 0, err
	}
	defer body.Close()
	tmp := dst + partExt
	f, err := os.Create(tmp)
	if err != nil {
		return 0, err
	}
	n, err := io.Copy(f, &countReader{r: body, tick: tick})
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err == nil && n == 0 {
		err = errors.New("the server sent an empty file")
	}
	if err != nil {
		os.Remove(tmp)
		return n, err
	}
	return n, os.Rename(tmp, dst)
}

type countReader struct {
	r    io.Reader
	n    int64
	tick func(int64)
}

func (c *countReader) Read(p []byte) (int, error) {
	n, err := c.r.Read(p)
	c.n += int64(n)
	if c.tick != nil && n > 0 {
		c.tick(c.n)
	}
	return n, err
}

// covers fetches cover.jpg for each album folder of the job that has no cover file.
func (c *Client) covers(ctx context.Context, j Job, m *Manifest, report func(Progress)) int {
	art := map[string]string{} // folder rel -> cover art id
	var order []string
	for _, s := range j.Songs {
		e, ok := m.Songs[s.ID]
		if !ok || s.CoverArt == "" {
			continue
		}
		d := path.Dir(e.Rel)
		if _, ok := art[d]; !ok {
			art[d] = s.CoverArt
			order = append(order, d)
		}
	}
	sort.Strings(order)
	got := 0
	for i, d := range order {
		if ctx.Err() != nil {
			break
		}
		abs := filepath.Join(j.Dir, filepath.FromSlash(d))
		if hasCover(abs) {
			continue
		}
		report(Progress{Phase: "cover", File: d, FilesDone: i, FilesTotal: len(order)})
		body, _, err := c.CoverArt(ctx, art[d], 1000)
		if err != nil {
			continue
		}
		tmp := filepath.Join(abs, "cover.jpg"+partExt)
		f, err := os.Create(tmp)
		if err == nil {
			_, err = io.Copy(f, io.LimitReader(body, 20<<20))
			if cerr := f.Close(); err == nil {
				err = cerr
			}
			if err == nil {
				err = os.Rename(tmp, filepath.Join(abs, "cover.jpg"))
			}
			if err != nil {
				os.Remove(tmp)
			} else {
				got++
			}
		}
		body.Close()
	}
	return got
}

func hasCover(dir string) bool {
	ents, err := os.ReadDir(dir)
	if err != nil {
		return false
	}
	for _, e := range ents {
		if hasCoverName(e.Name()) {
			return true
		}
	}
	return false
}

// Kept returns the mirror paths of the songs that were removed from the
// computer after they reached the player. A sync must never treat those as
// "gone from the PC" and remove them from the player.
func (m *Manifest) Kept() []string {
	var out []string
	for _, e := range m.Songs {
		if e.Cleaned {
			out = append(out, e.Rel)
		}
	}
	sort.Strings(out)
	return out
}

// Cleanup removes from the mirror the downloaded songs that onPlayer confirms
// are on the player (it gets the mirror path and the file's size), marks them
// Cleaned, then removes cover files from album folders that hold no song any
// more, and empty folders. It returns the mirror paths it removed.
func (m *Manifest) Cleanup(dir string, onPlayer func(rel string, size int64) bool) ([]string, error) {
	var removed []string
	dirs := map[string]bool{}
	ids := make([]string, 0, len(m.Songs))
	for id := range m.Songs {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	for _, id := range ids {
		e := m.Songs[id]
		if e.Cleaned {
			continue
		}
		abs := filepath.Join(dir, filepath.FromSlash(e.Rel))
		fi, err := os.Stat(abs)
		if err != nil || !fi.Mode().IsRegular() || !onPlayer(e.Rel, fi.Size()) {
			continue
		}
		if err := os.Remove(abs); err != nil {
			return removed, err
		}
		e.Cleaned = true
		m.Songs[id] = e
		removed = append(removed, e.Rel)
		dirs[path.Dir(e.Rel)] = true
	}
	for d := range dirs {
		abs := filepath.Join(dir, filepath.FromSlash(d))
		ents, err := os.ReadDir(abs)
		if err != nil {
			continue
		}
		audio := false
		for _, en := range ents {
			if !en.IsDir() && !hasCoverName(en.Name()) && !strings.HasPrefix(en.Name(), ".") {
				audio = true
			}
		}
		if audio {
			continue
		}
		for _, en := range ents {
			if hasCoverName(en.Name()) || en.Name() == ".DS_Store" {
				os.Remove(filepath.Join(abs, en.Name()))
			}
		}
		// Remove the album folder, then the artist folder, when they are empty.
		for p := abs; p != filepath.Clean(dir) && strings.HasPrefix(p, filepath.Clean(dir)); p = filepath.Dir(p) {
			if os.Remove(p) != nil {
				break
			}
		}
	}
	if len(removed) > 0 {
		if err := m.Save(dir); err != nil {
			return removed, err
		}
	}
	return removed, nil
}

func hasCoverName(name string) bool {
	switch strings.ToLower(name) {
	case "cover.jpg", "cover.jpeg", "folder.jpg", "folder.jpeg", "cover.png", "folder.png":
		return true
	}
	return false
}
