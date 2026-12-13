package ui

import (
	"bytes"
	"encoding/base64"
	"image"
	"image/color"
	"image/jpeg"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestCoversAreSmallAndOnlyForKnownFiles(t *testing.T) {
	base := t.TempDir()
	player := filepath.Join(base, "player")
	lib := filepath.Join(base, "pc")
	writeFile(t, filepath.Join(lib, "A", "1.mp3"))
	writeFile(t, filepath.Join(lib, "B", "2.mp3"))
	writeFile(t, filepath.Join(player, "MUSIC", "A", "1.mp3"))
	img := image.NewRGBA(image.Rect(0, 0, 1000, 800))
	img.Set(1, 1, color.White)
	var big bytes.Buffer
	if err := jpeg.Encode(&big, img, nil); err != nil {
		t.Fatal(err)
	}
	for _, d := range []string{filepath.Join(lib, "A"), filepath.Join(player, "MUSIC", "A")} {
		if err := os.WriteFile(filepath.Join(d, "cover.jpg"), big.Bytes(), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("SONGBINDLE_CONFIG_DIR", filepath.Join(base, "cfg"))
	t.Setenv("SONGBINDLE_DRIVE", player)
	a := New()
	a.Storages()
	if _, err := a.AddLibraryFolderPath(lib); err != nil {
		t.Fatal(err)
	}

	small := func(url string, err error) {
		t.Helper()
		b64, ok := strings.CutPrefix(url, "data:image/jpeg;base64,")
		if err != nil || !ok {
			t.Fatalf("%.40q %v", url, err)
		}
		raw, _ := base64.StdEncoding.DecodeString(b64)
		c, err := jpeg.DecodeConfig(bytes.NewReader(raw))
		if err != nil || c.Width != coverSide || c.Height != 256 {
			t.Fatalf("%+v %v", c, err)
		}
	}
	small(a.PcCover("a/1.MP3"))
	small(a.PlayerCover(player, "MUSIC/A/1.mp3"))

	if u, err := a.PcCover("B/2.mp3"); u != "" || err != nil {
		t.Fatalf("a track without a picture has no cover: %.40q %v", u, err)
	}
	if _, err := a.PcCover("../outside.mp3"); err == nil {
		t.Fatal("a file outside the library must be refused")
	}
	if _, err := a.PlayerCover(player, "../pc/A/1.mp3"); err == nil {
		t.Fatal("a file outside the player's library must be refused")
	}
}
