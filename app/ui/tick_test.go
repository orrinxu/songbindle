package ui

import (
	"path/filepath"
	"testing"

	"github.com/zanidnik-lgtm/songbindle/internal/plan"
	"github.com/zanidnik-lgtm/songbindle/internal/rules"
)

func TestTickedPlaylistsAreTheOnesSent(t *testing.T) {
	base := t.TempDir()
	player := filepath.Join(base, "player")
	one := "MUSIC/Artist/Album/1.mp3"
	writeFile(t, filepath.Join(player, filepath.FromSlash(one)))
	t.Setenv("SONGBINDLE_CONFIG_DIR", filepath.Join(base, "cfg"))
	t.Setenv("SONGBINDLE_DRIVE", player)
	a := New()
	a.Storages()
	send := func() {
		t.Helper()
		if _, err := a.TasteSend(player, []SendItem{{Name: "Mine", Paths: []string{one}}}); err != nil {
			t.Fatal(err)
		}
	}
	mine := func() ManualSummary {
		t.Helper()
		l, err := a.ManualList(player)
		if err != nil || len(l) != 1 {
			t.Fatalf("%+v %v", l, err)
		}
		return l[0]
	}
	status := func(name string) plan.Status {
		t.Helper()
		p, err := a.ReviewPlan(player)
		if err != nil {
			t.Fatal(err)
		}
		for _, it := range p.Items {
			if it.Name == name {
				return it.Status
			}
		}
		return ""
	}

	// A new playlist is ticked.
	send()
	if mine().Off || status("Mine") != plan.New {
		t.Fatalf("%+v %v", mine(), status("Mine"))
	}
	if err := a.ManualTick([]string{mine().ID}, false); err != nil {
		t.Fatal(err)
	}
	if !mine().Off || status("Mine") != plan.Off {
		t.Fatalf("%+v %v", mine(), status("Mine"))
	}
	if err := a.ManualTick([]string{"nope"}, true); err == nil {
		t.Fatal("ticked a playlist that does not exist")
	}
	// Chosen again from a pasted list: ticked again.
	send()
	if mine().Off {
		t.Fatal("a playlist just chosen stayed unticked")
	}

	// A rule keeps its tick through a save.
	if err := a.SaveRules(rules.File{Playlists: []rules.Rule{{Name: "All", Off: true}}}); err != nil {
		t.Fatal(err)
	}
	v, err := a.Rules()
	if err != nil {
		t.Fatal(err)
	}
	if len(v.File.Playlists) != 1 || !v.File.Playlists[0].Off || status("All") != plan.Off {
		t.Fatalf("%+v", v)
	}
}
