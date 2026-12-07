package vt

import (
	"bytes"
	"encoding/base64"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"reflect"
	"testing"
)

func TestSnapshotReplaysImages(t *testing.T) {
	for _, output := range []string{
		"12345678901234567890\x1b_Ga=T,f=24,s=1,v=1,i=42,p=7,q=2;/wAA\x1b\\TAIL",
		"\x1b[3;5H\x1b_Ga=T,f=24,s=1,v=1,i=42,p=7,q=2;/wAA\x1b\\TEXT",
		"\x1b_Ga=T,f=24,s=1,v=1,i=42,p=7,q=2;/wAA\x1b\\\r\n\r\n\r\n\r\n\r\nTEXT",
		"\x1b_Ga=T,f=24,s=1,v=1,i=42,p=7,q=2;/wAA\x1b\\\x1b[?1049hALT",
	} {
		source, err := New(20, 4, -1)
		if err != nil {
			t.Fatal(err)
		}
		source.Resize(20, 4, 8, 16)
		source.Write([]byte(output))
		data, err := source.Snapshot()
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Contains(data, []byte("\x1b_G")) {
			t.Fatal("snapshot omitted image")
		}
		restored, err := New(20, 4, -1)
		if err != nil {
			t.Fatal(err)
		}
		restored.Resize(20, 4, 8, 16)
		restored.Write(data)
		again, err := restored.Snapshot()
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Contains(again, []byte("i=42")) {
			t.Fatal("restored terminal lost image")
		}
		before, _ := source.imagePlacements()
		after, _ := restored.imagePlacements()
		if !reflect.DeepEqual(before, after) {
			t.Fatalf("placements changed: %v != %v", before, after)
		}
		if bytes.Contains([]byte(output), []byte("1049h")) {
			source.Write([]byte("\x1b[?1049l"))
			restored.Write([]byte("\x1b[?1049l"))
			before, _ = source.imagePlacements()
			after, _ = restored.imagePlacements()
			if !reflect.DeepEqual(before, after) {
				t.Fatalf("primary placements changed: %v != %v", before, after)
			}
		}
		a, _ := source.ActiveText()
		b, _ := restored.ActiveText()
		if !bytes.Equal(a, b) {
			t.Fatalf("text changed: %q != %q", a, b)
		}
		x, y := source.CursorPosition()
		rx, ry := restored.CursorPosition()
		if x != rx || y != ry {
			t.Fatal("cursor changed")
		}
		source.Close()
		restored.Close()
	}
}

func TestSnapshotPNGAndImageDeletion(t *testing.T) {
	source, _ := New(20, 4, -1)
	defer source.Close()
	source.Resize(20, 4, 8, 16)
	img := image.NewNRGBA(image.Rect(0, 0, 2, 2))
	img.SetNRGBA(0, 0, color.NRGBA{R: 255, A: 128})
	var encoded bytes.Buffer
	if err := png.Encode(&encoded, img); err != nil {
		t.Fatal(err)
	}
	source.Write([]byte(fmt.Sprintf("\x1b_Ga=T,f=100,i=99,p=1,q=2;%s\x1b\\", base64.StdEncoding.EncodeToString(encoded.Bytes()))))
	before, err := source.imagePlacements()
	if err != nil || len(before) != 1 {
		t.Fatalf("PNG not ingested: %v %v", before, err)
	}
	restored, _ := New(20, 4, -1)
	defer restored.Close()
	restored.Resize(20, 4, 8, 16)
	data, _ := source.Snapshot()
	restored.Write(data)
	after, _ := restored.imagePlacements()
	if !reflect.DeepEqual(before, after) {
		t.Fatalf("PNG changed: %v != %v", before, after)
	}
	source.Write([]byte("\x1b_Ga=d,d=I,i=99,q=2\x1b\\"))
	data, _ = source.Snapshot()
	restored.Write(data)
	after, _ = restored.imagePlacements()
	if len(after) != 0 {
		t.Fatal("deleted image resurrected")
	}
}

func TestSnapshotResumesChunkedImage(t *testing.T) {
	source, _ := New(20, 4, -1)
	defer source.Close()
	source.Resize(20, 4, 8, 16)
	source.Write([]byte("\x1b_Ga=T,f=24,s=2,v=1,i=71,p=3,q=2,m=1;/wAA\x1b\\"))
	data, err := source.Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	restored, _ := New(20, 4, -1)
	defer restored.Close()
	restored.Resize(20, 4, 8, 16)
	restored.Write(data)
	tail := []byte("\x1b_Gm=0;AP8A\x1b\\")
	source.Write(tail)
	restored.Write(tail)
	before, _ := source.imagePlacements()
	after, _ := restored.imagePlacements()
	if len(before) != 1 || !reflect.DeepEqual(before, after) {
		t.Fatalf("unfinished image lost: %v != %v", before, after)
	}
}

func TestSnapshotLargeImageRoundtrip(t *testing.T) {
	source, _ := New(80, 24, -1)
	defer source.Close()
	source.Resize(80, 24, 8, 16)
	pixels := bytes.Repeat([]byte{12, 34, 56}, 64*64)
	for offset := 0; offset < len(pixels); offset += 3072 {
		end := min(offset+3072, len(pixels))
		more := 0
		if end < len(pixels) {
			more = 1
		}
		header := ""
		if offset == 0 {
			header = "a=T,f=24,s=64,v=64,i=501,p=1,q=2,"
		}
		source.Write([]byte(fmt.Sprintf("\x1b_G%sm=%d;%s\x1b\\", header, more, base64.StdEncoding.EncodeToString(pixels[offset:end]))))
	}
	restored, _ := New(80, 24, -1)
	defer restored.Close()
	restored.Resize(80, 24, 8, 16)
	data, err := source.Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	restored.Write(data)
	before, _ := source.imagePlacements()
	after, _ := restored.imagePlacements()
	if len(before) != 1 || !reflect.DeepEqual(before, after) {
		t.Fatal("large image changed during chunked replay")
	}
}
