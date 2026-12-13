package ui

import (
	"encoding/base64"
	"errors"
	"path/filepath"
	"strings"

	"github.com/zanidnik-lgtm/songbindle/internal/artembed"
	"github.com/zanidnik-lgtm/songbindle/internal/library"
	musicsync "github.com/zanidnik-lgtm/songbindle/internal/sync"
)

// coverSide is the longest side, in pixels, of the pictures the album grid and
// the playlist list show.
const coverSide = 320

// coverURL returns a small picture of the audio file at abs as a data: URL, or
// "" when it has none that can be read. It only reads.
func coverURL(abs string) string {
	mime, data, _ := library.ReadArt(abs)
	if mime == "" {
		return ""
	}
	small, _, err := artembed.PrepareJPEG(data, coverSide)
	if err != nil {
		return ""
	}
	return "data:image/jpeg;base64," + base64.StdEncoding.EncodeToString(small)
}

// PcCover returns a small cover for one PC track (by its library-relative path).
func (a *App) PcCover(rel string) (string, error) {
	sc, err := a.pcScan(false)
	if err != nil {
		return "", err
	}
	for _, s := range sc.Files {
		if s.Kind == musicsync.Audio && strings.EqualFold(s.Rel, rel) {
			return coverURL(s.Abs), nil
		}
	}
	return "", errors.New(rel + " is not in the PC library any more")
}

// PlayerCover returns a small cover for one audio file on the player.
func (a *App) PlayerCover(root, rel string) (string, error) {
	ts, err := a.knownOnPlayer(root, []string{rel})
	if err != nil {
		return "", err
	}
	return coverURL(filepath.Join(root, filepath.FromSlash(ts[0].Path))), nil
}
