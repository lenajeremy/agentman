package daemon

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"os"
	"path/filepath"
	"reflect"
	"testing"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/source"
)

// picturePNG is a real PNG, side pixels across.
func picturePNG(t *testing.T, side int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, side, side))
	for x := range side {
		for y := range side {
			img.Set(x, y, color.RGBA{R: uint8(x), G: uint8(y), B: 200, A: 255})
		}
	}
	var out bytes.Buffer
	if err := png.Encode(&out, img); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

func TestAPhoneChoosesAPictureFromTheMacsFolders(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	project := filepath.Join(home, "code", "site")
	write := func(rel string, data []byte) {
		t.Helper()
		full := filepath.Join(home, rel)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	logo := picturePNG(t, 600)
	write("code/site/logo.png", logo)
	write("code/site/Icon.JPG", []byte("not really a picture"))
	write("code/site/notes.md", []byte("# notes"))
	write("code/site/.hidden.png", logo)
	write(".ssh/key.png", logo)
	outside := filepath.Join(t.TempDir(), "secret.png")
	if err := os.WriteFile(outside, logo, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(project, "linked.png")); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(project, "public"), 0o755); err != nil {
		t.Fatal(err)
	}

	d := New(source.NewRegistry(), nil)
	ctx := context.Background()

	// Its pictures beside its folders; not other files, hidden ones, or
	// links out.
	event := d.HandleFrom(ctx, "app-1", protocol.Request{Type: protocol.ReqListDirectories, Path: "code/site", WithPictures: true})
	if event.Type != protocol.EvtDirectories || !reflect.DeepEqual(event.Pictures, []string{"Icon.JPG", "logo.png"}) ||
		!reflect.DeepEqual(event.Directories, []string{"public"}) {
		t.Fatalf("listing = %+v", event)
	}
	// None in a folder is said, as [].
	event = d.HandleFrom(ctx, "app-1", protocol.Request{Type: protocol.ReqListDirectories, Path: "code/site/public", WithPictures: true})
	if raw, _ := json.Marshal(event); event.Pictures == nil || !bytes.Contains(raw, []byte(`"pictures":[]`)) {
		t.Fatalf("an empty folder's listing = %s", raw)
	}
	// Asked without, a listing is as it was.
	if event := d.HandleFrom(ctx, "app-1", protocol.Request{Type: protocol.ReqListDirectories, Path: "code/site"}); event.Pictures != nil {
		t.Fatalf("pictures listed unasked: %v", event.Pictures)
	}

	// A picture comes shrunk to the size asked, as PNG.
	event = d.HandleFrom(ctx, "app-1", protocol.Request{Type: protocol.ReqReadPicture, Path: "code/site/logo.png", Size: 64})
	if event.Type != protocol.EvtPicture || event.Picture == nil {
		t.Fatalf("read = %+v", event)
	}
	data, err := base64.StdEncoding.DecodeString(event.Picture.Data)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(sipsPath); err == nil {
		shrunk, err := png.DecodeConfig(bytes.NewReader(data))
		if err != nil || event.Picture.Type != "png" || shrunk.Width != 64 || shrunk.Height != 64 {
			t.Fatalf("shrunk = %+v, %v (%s)", shrunk, err, event.Picture.Type)
		}
	} else if !bytes.Equal(data, logo) {
		t.Fatal("without sips, the picture should come as it is")
	}

	for _, refused := range []protocol.Request{
		{Type: protocol.ReqReadPicture, Path: "code/site/Icon.JPG"},    // not a picture inside
		{Type: protocol.ReqReadPicture, Path: "code/site/linked.png"},  // a link out
		{Type: protocol.ReqReadPicture, Path: "code/site/.hidden.png"}, // hidden
		{Type: protocol.ReqReadPicture, Path: ".ssh/key.png"},          // a hidden folder
		{Type: protocol.ReqReadPicture, Path: "code/site/notes.md"},    // not a picture's name
		{Type: protocol.ReqReadPicture, Path: "code/../code/site/logo.png"},
		{Type: protocol.ReqReadPicture, Path: outside},
		{Type: protocol.ReqReadPicture, Path: "code/site/missing.png"},
		{Type: protocol.ReqReadPicture, Path: "code/site/logo.png", Size: 4096},
	} {
		if event := d.HandleFrom(ctx, "app-1", refused); event.Type != protocol.EvtError {
			t.Errorf("%s (size %d): read = %+v", refused.Path, refused.Size, event)
		}
	}
}
