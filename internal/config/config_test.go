package config

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/zanidnik-lgtm/songbindle/internal/m3u"
	"github.com/zanidnik-lgtm/songbindle/internal/rules"
)

func TestMissingFileIsEmpty(t *testing.T) {
	f, err := Store{Dir: t.TempDir()}.Load()
	if err != nil || f.Playlists == nil || len(f.Playlists) != 0 {
		t.Fatalf("Load = %+v, %v", f, err)
	}
}

func TestSaveLoadRoundTripAndCLIReadsIt(t *testing.T) {
	s := Store{Dir: filepath.Join(t.TempDir(), "Songbindle")}
	f := &rules.File{Playlists: []rules.Rule{{
		Name: "Jazz", Match: "any", Sort: "year", Limit: 50,
		Conds: []rules.Cond{{Field: "genre", Op: "is", Value: "Jazz"}},
	}}}
	if err := s.Save(f); err != nil {
		t.Fatal(err)
	}
	got, err := s.Load()
	if err != nil || len(got.Playlists) != 1 || got.Playlists[0].Limit != 50 || got.Playlists[0].Match != "any" {
		t.Fatalf("Load = %+v, %v", got, err)
	}
	// The command-line tool loads the same file with rules.Load.
	if _, err := rules.Load(s.RulesPath()); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(s.RulesPath() + ".tmp"); err == nil {
		t.Fatal("temp file left behind")
	}
}

func TestSaveRejectsBadAndDuplicateRules(t *testing.T) {
	s := Store{Dir: t.TempDir()}
	bad := &rules.File{Playlists: []rules.Rule{{Name: "x", Conds: []rules.Cond{{Field: "year", Op: "contains", Value: "1"}}}}}
	if s.Save(bad) == nil {
		t.Fatal("saved an invalid rule")
	}
	dup := &rules.File{Playlists: []rules.Rule{{Name: "A:B"}, {Name: "a_b"}}}
	if s.Save(dup) == nil {
		t.Fatal("saved two playlists with one file name")
	}
	if _, err := os.Stat(s.RulesPath()); err == nil {
		t.Fatal("a failed save wrote a file")
	}
}

func TestSetStyleKeepsRules(t *testing.T) {
	s := Store{Dir: t.TempDir()}
	s.Save(&rules.File{Playlists: []rules.Rule{{Name: "A"}}})
	st := m3u.Style{Ext: ".m3u", BOM: true}
	if err := s.SetStyle(st, "MUSIC/Playlists"); err != nil {
		t.Fatal(err)
	}
	f, _ := s.Load()
	if f.Style == nil || *f.Style != st || f.Dir != "MUSIC/Playlists" || len(f.Playlists) != 1 {
		t.Fatalf("after SetStyle: %+v", f)
	}
}

// userConfig points os.UserConfigDir at a throwaway folder on every system.
func userConfig(t *testing.T) string {
	t.Helper()
	home := t.TempDir()
	t.Setenv("APPDATA", home)
	t.Setenv("XDG_CONFIG_HOME", home)
	t.Setenv("HOME", home)
	d, err := os.UserConfigDir()
	if err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(d, 0o755); err != nil {
		t.Fatal(err)
	}
	return d
}

func TestDefaultStartsAsACopyOfTheOldFolder(t *testing.T) {
	d := userConfig(t)
	old := filepath.Join(d, legacyDir)
	os.MkdirAll(old, 0o755)
	os.WriteFile(filepath.Join(old, "settings.json"), []byte("one"), 0o644)
	s, err := Default()
	if err != nil || s.Dir != filepath.Join(d, "Songbindle") {
		t.Fatalf("Default = %+v, %v", s, err)
	}
	if b, _ := os.ReadFile(filepath.Join(s.Dir, "settings.json")); string(b) != "one" {
		t.Fatalf("settings not copied: %q", b)
	}
	if _, err := os.Stat(filepath.Join(old, "settings.json")); err != nil {
		t.Fatal("the old folder was changed")
	}
	// Only once: later changes in the old folder never overwrite the new one.
	os.WriteFile(filepath.Join(old, "settings.json"), []byte("two"), 0o644)
	Default()
	if b, _ := os.ReadFile(filepath.Join(s.Dir, "settings.json")); string(b) != "one" {
		t.Fatalf("copied again: %q", b)
	}
	if left, _ := filepath.Glob(filepath.Join(d, "Songbindle-copy-*")); len(left) != 0 {
		t.Fatalf("temporary folder left behind: %v", left)
	}
}

func TestDefaultWithoutAnOldFolderCreatesNothing(t *testing.T) {
	d := userConfig(t)
	s, err := Default()
	if err != nil || s.Dir != filepath.Join(d, "Songbindle") {
		t.Fatalf("Default = %+v, %v", s, err)
	}
	if _, err := os.Stat(s.Dir); err == nil {
		t.Fatal("folder created before anything was saved")
	}
}
