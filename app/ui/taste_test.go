package ui

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestTasteWriteWritesOnlyTheChosenPlaylists(t *testing.T) {
	base := t.TempDir()
	player := filepath.Join(base, "player")
	writeFile(t, filepath.Join(player, "MUSIC", "Artist", "Album", "1.mp3"))
	writeFile(t, filepath.Join(player, "MUSIC", "Artist", "Album", "2.mp3"))
	t.Setenv("SONGBINDLE_CONFIG_DIR", filepath.Join(base, "cfg"))
	t.Setenv("SONGBINDLE_DRIVE", player)
	a := New()
	a.Storages()
	one, two := "MUSIC/Artist/Album/1.mp3", "MUSIC/Artist/Album/2.mp3"

	// Saved earlier and still waiting for the review: a direct write leaves it alone.
	if _, err := a.TasteSend(player, []SendItem{{Name: "Waiting", Paths: []string{one}}}); err != nil {
		t.Fatal(err)
	}
	// A playlist Songbindle did not write: never replaced.
	foreign := filepath.Join(player, "MUSIC", "Theirs"+playlistExt(t, a, player))
	if err := os.WriteFile(foreign, []byte("theirs"), 0o644); err != nil {
		t.Fatal(err)
	}

	r, err := a.TasteWrite(player, []SendItem{{Name: "Νύχτες", Paths: []string{two, one}}, {Name: "Theirs", Paths: []string{one}}})
	if err != nil {
		t.Fatal(err)
	}
	if len(r.Written) != 1 || r.Written[0] != "Νύχτες" || len(r.Replaced) != 0 || len(r.Refused) != 1 || r.Refused[0] != "Theirs" {
		t.Fatalf("%+v", r)
	}
	if b, _ := os.ReadFile(foreign); string(b) != "theirs" {
		t.Fatalf("a foreign playlist was changed: %s", b)
	}
	lists, _ := filepath.Glob(filepath.Join(player, "MUSIC", "*"+filepath.Ext(foreign)))
	if len(lists) != 2 {
		t.Fatalf("playlists on the player: %v", lists)
	}
	read := func() string {
		b, err := os.ReadFile(filepath.Join(player, "MUSIC", "Νύχτες"+filepath.Ext(foreign)))
		if err != nil {
			t.Fatal(err)
		}
		return string(b)
	}
	if s := read(); strings.Index(s, "2.mp3") < 0 || strings.Index(s, "2.mp3") > strings.Index(s, "1.mp3") {
		t.Fatalf("order: %s", s)
	}

	// The same list again is already there; a changed one replaces its own file.
	if r, err = a.TasteWrite(player, []SendItem{{Name: "Νύχτες", Paths: []string{two, one}}}); err != nil || len(r.Written)+len(r.Replaced) != 0 || len(r.Same) != 1 {
		t.Fatalf("%+v %v", r, err)
	}
	if r, err = a.TasteWrite(player, []SendItem{{Name: "Νύχτες", Paths: []string{one}}}); err != nil || len(r.Replaced) != 1 || strings.Contains(read(), "2.mp3") {
		t.Fatalf("%+v %v", r, err)
	}

	// The one that waited is still in the review.
	p, err := a.ReviewPlan(player)
	if err != nil || p.Pending() != 1 {
		t.Fatalf("%+v %v", p, err)
	}
	if _, err := a.TasteWrite(player, nil); err == nil {
		t.Fatal("wrote nothing without saying so")
	}
}

// playlistExt is the extension playlists get with the settings in use.
func playlistExt(t *testing.T, a *App, root string) string {
	t.Helper()
	p, err := a.ReviewPlan(root)
	if err != nil {
		t.Fatal(err)
	}
	if p.Dir != "MUSIC" {
		t.Fatalf("playlists go to %q", p.Dir)
	}
	return p.Style.Ext
}
