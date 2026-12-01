package daemon

import (
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// A phone chooses a project's picture from the Mac's own files, as the Mac
// app does: pictures in the folders under home a phone may browse, by the
// same rules (no dot-folders, no private ones, no links out).

// pictureExtensions are the pictures offered: those macOS reads.
var pictureExtensions = map[string]bool{
	".png": true, ".jpg": true, ".jpeg": true, ".gif": true, ".webp": true,
	".heic": true, ".heif": true, ".tif": true, ".tiff": true, ".bmp": true,
	".ico": true, ".icns": true,
}

const (
	// maxPictureFile bounds a picture read to be shrunk.
	maxPictureFile = 50 << 20
	// maxUnshrunkPicture bounds one sent as it is, where it can't be shrunk:
	// it must cross the relay.
	maxUnshrunkPicture = 2 << 20
	// Picture sizes asked for, in pixels across: a row's preview up to a
	// tile's picture.
	minPictureSide     = 32
	maxPictureSide     = 512
	defaultPictureSide = 256
	// sips is macOS's own image tool, which reads every kind offered.
	sipsPath = "/usr/bin/sips"
)

// listLaunchPictures is the pictures in a folder a phone may browse.
func listLaunchPictures(raw string) ([]string, error) {
	dir, err := launchDirectory(raw, true)
	if err != nil {
		return nil, err
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, fmt.Errorf("daemon: cannot browse directory: %w", err)
	}
	names := []string{}
	for _, entry := range entries {
		if len(names) == 200 {
			break
		}
		if isPictureName(entry.Name()) && entry.Type().IsRegular() {
			names = append(names, entry.Name())
		}
	}
	sort.Strings(names)
	return names, nil
}

func isPictureName(name string) bool {
	return name != "" && !strings.HasPrefix(name, ".") && !privatePart(name) &&
		pictureExtensions[strings.ToLower(filepath.Ext(name))]
}

// validatePicturePath checks a picture's path for shape: a picture's name
// in a folder a phone may browse.
func validatePicturePath(raw string, side int) error {
	folder, name := path.Split(raw)
	if err := validateLaunchPath(strings.TrimSuffix(folder, "/"), true); err != nil {
		return err
	}
	if !isPictureName(name) || strings.ContainsAny(name, "\\\x00") {
		return errors.New("daemon: that isn't a picture Agentman can show")
	}
	if side != 0 && (side < minPictureSide || side > maxPictureSide) {
		return errors.New("daemon: that picture size isn't offered")
	}
	return nil
}

// readLaunchPicture is a picture under home, shrunk to side pixels across
// (0 for a tile's), as PNG; where it can't be shrunk, the file as it is.
func readLaunchPicture(ctx context.Context, raw string, side int) (protocol.PictureContent, error) {
	if err := validatePicturePath(raw, side); err != nil {
		return protocol.PictureContent{}, err
	}
	if side == 0 {
		side = defaultPictureSide
	}
	folder, name := path.Split(raw)
	dir, err := launchDirectory(strings.TrimSuffix(folder, "/"), true)
	if err != nil {
		return protocol.PictureContent{}, err
	}
	// Opened without following a link, and checked once open: a file
	// swapped for a link meanwhile is never read through it.
	file, err := os.OpenFile(filepath.Join(dir, name), os.O_RDONLY|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return protocol.PictureContent{}, errors.New("daemon: that picture isn't there any more")
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return protocol.PictureContent{}, errors.New("daemon: that isn't a picture Agentman can show")
	}
	if info.Size() > maxPictureFile {
		return protocol.PictureContent{}, errors.New("daemon: that picture is too large to use")
	}
	if data, ok := shrinkPicture(ctx, file, filepath.Ext(name), side); ok {
		return protocol.PictureContent{Data: encodePicture(data), Type: "png"}, nil
	}
	// No sips, or it couldn't read it: the file itself, if the apps can
	// show it and it is small enough to send.
	if _, err := file.Seek(0, io.SeekStart); err != nil {
		return protocol.PictureContent{}, errors.New("daemon: that picture couldn't be read")
	}
	if info.Size() > maxUnshrunkPicture {
		return protocol.PictureContent{}, errors.New("daemon: that picture is too large to send")
	}
	data, err := io.ReadAll(io.LimitReader(file, maxUnshrunkPicture))
	if err != nil {
		return protocol.PictureContent{}, errors.New("daemon: that picture couldn't be read")
	}
	kind := pictureType(data)
	if kind == "" {
		return protocol.PictureContent{}, errors.New("daemon: that isn't a picture Agentman can show")
	}
	return protocol.PictureContent{Data: encodePicture(data), Type: kind}, nil
}

// shrinkPicture makes a PNG of the picture side pixels across with sips,
// from a copy of the open file, so sips never opens the path itself.
func shrinkPicture(ctx context.Context, file *os.File, ext string, side int) ([]byte, bool) {
	if _, err := os.Stat(sipsPath); err != nil {
		return nil, false
	}
	dir, err := os.MkdirTemp("", "agentman-picture-")
	if err != nil {
		return nil, false
	}
	defer os.RemoveAll(dir)
	in := filepath.Join(dir, "in"+strings.ToLower(ext))
	out := filepath.Join(dir, "out.png")
	kept, err := os.OpenFile(in, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return nil, false
	}
	_, err = io.Copy(kept, io.LimitReader(file, maxPictureFile))
	if closeErr := kept.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return nil, false
	}
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, sipsPath, "-s", "format", "png", "-Z", strconv.Itoa(side), in, "--out", out)
	if err := cmd.Run(); err != nil {
		return nil, false
	}
	data, err := os.ReadFile(out)
	if err != nil || pictureType(data) != "png" || len(data) > MaxPictureBytes {
		return nil, false
	}
	return data, true
}

func encodePicture(data []byte) string {
	return base64.StdEncoding.EncodeToString(data)
}
