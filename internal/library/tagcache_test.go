package library

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

// id3 is a minimal MP3: an ID3v2.3 tag with a title and an artist, then a few bytes.
func id3(title, artist string) []byte {
	frame := func(id, v string) []byte {
		body := append([]byte{0}, v...) // ISO-8859-1
		n := len(body)
		return append([]byte{id[0], id[1], id[2], id[3], byte(n >> 24), byte(n >> 16), byte(n >> 8), byte(n), 0, 0}, body...)
	}
	frames := append(frame("TIT2", title), frame("TPE1", artist)...)
	n := len(frames)
	head := []byte{'I', 'D', '3', 3, 0, 0, byte(n >> 21 & 0x7f), byte(n >> 14 & 0x7f), byte(n >> 7 & 0x7f), byte(n & 0x7f)}
	return append(append(head, frames...), 0xff, 0xfb, 0x90, 0x00)
}

func TestScanRemembersTagsUntilTheFileChanges(t *testing.T) {
	root := t.TempDir()
	cachePath := filepath.Join(t.TempDir(), "tags-cache.json")
	song := filepath.Join(root, "MUSIC", "X", "a.mp3")
	if err := os.MkdirAll(filepath.Dir(song), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(song, id3("One", "X"), 0o644); err != nil {
		t.Fatal(err)
	}
	when := time.Date(2026, 1, 2, 3, 4, 6, 0, time.UTC)
	os.Chtimes(song, when, when)

	scan := func() Track {
		t.Helper()
		c := OpenTagCache(cachePath)
		tracks, _, err := ScanWith(root, c)
		if err != nil {
			t.Fatal(err)
		}
		if err := c.Save(root); err != nil {
			t.Fatal(err)
		}
		if len(tracks) != 1 {
			t.Fatalf("got %d tracks", len(tracks))
		}
		return tracks[0]
	}

	if tr := scan(); tr.Title != "One" || tr.Artist != "X" || !tr.Tagged || tr.Path != "MUSIC/X/a.mp3" {
		t.Fatalf("first scan: %+v", tr)
	}

	// Same size, same time: the saved tags are used and the file is not opened.
	os.WriteFile(song, id3("Two", "Y"), 0o644)
	os.Chtimes(song, when, when)
	if tr := scan(); tr.Title != "One" || !tr.Added.Equal(when) {
		t.Fatalf("expected the remembered tags, got %+v", tr)
	}

	// A new time means the file changed: read again.
	later := when.Add(time.Hour)
	os.Chtimes(song, later, later)
	if tr := scan(); tr.Title != "Two" || tr.Artist != "Y" {
		t.Fatalf("expected the new tags, got %+v", tr)
	}

	// A file that is gone is forgotten.
	os.Remove(song)
	c := OpenTagCache(cachePath)
	if _, _, err := ScanWith(root, c); err != nil {
		t.Fatal(err)
	}
	c.Save(root)
	if n := len(OpenTagCache(cachePath).entries); n != 0 {
		t.Fatalf("%d entries left for a deleted file", n)
	}
}

func TestNilTagCacheReadsTheFile(t *testing.T) {
	p := filepath.Join(t.TempDir(), "a.mp3")
	os.WriteFile(p, id3("Solo", "Z"), 0o644)
	fi, _ := os.Stat(p)
	var c *TagCache
	tr, err := c.Read(p, fi.Size(), fi.ModTime())
	if err != nil || tr.Title != "Solo" {
		t.Fatalf("%+v %v", tr, err)
	}
	if err := c.Save(); err != nil {
		t.Fatal(err)
	}
}
