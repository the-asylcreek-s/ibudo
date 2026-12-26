package vt

import (
	"bytes"
	"fmt"
	"testing"
)

// scrollbackEmulator holds a populated terminal: styled lines in scrollback and a title.
func scrollbackEmulator(b *testing.B, lines int) *Emulator {
	b.Helper()
	e, err := NewWithScrollback(200, 50, -1, 64<<20, nil)
	if err != nil {
		b.Fatal(err)
	}
	b.Cleanup(e.Close)
	var out bytes.Buffer
	out.WriteString("\x1b]2;bench title\x07")
	for i := range lines {
		fmt.Fprintf(&out, "\x1b[3%dmline %06d \x1b[0mthe quick brown fox jumps over the lazy dog 0123456789\r\n", i%8, i)
	}
	e.Write(out.Bytes())
	return e
}

func BenchmarkSnapshotWithLimit(b *testing.B) {
	e := scrollbackEmulator(b, 20000)
	b.ReportAllocs()
	var size int
	for b.Loop() {
		data, err := e.SnapshotWithLimit(60 << 20)
		if err != nil {
			b.Fatal(err)
		}
		size = len(data)
	}
	b.ReportMetric(float64(size), "snapshot-bytes")
}

// BenchmarkPTYOutputPipeline is the emulator share of one PTY chunk: parse, then
// whatever the read loop does to notice a title or working directory change.
func BenchmarkPTYOutputPipeline(b *testing.B) {
	e, err := New(200, 50, -1)
	if err != nil {
		b.Fatal(err)
	}
	defer e.Close()
	e.Write([]byte("\x1b]2;a reasonably long window title set once before the flood\x07\x1b]7;file://host/Users/someone/projects/some/deep/dir\x07"))
	e.TakeMetadataChanges()
	var chunk bytes.Buffer
	for i := range 400 {
		fmt.Fprintf(&chunk, "\x1b[3%dmflood line %d\x1b[0m output output output\r\n", i%8, i)
	}
	data := chunk.Bytes()
	b.SetBytes(int64(len(data)))
	b.ReportAllocs()
	for b.Loop() {
		e.Write(data)
		e.TakeStatusEvents()
		if title, pwd := e.TakeMetadataChanges(); title != TitleUnchanged || pwd {
			_, _ = e.TitleReport(), e.PWDReport()
		}
		e.TakeScreenChange()
	}
}

// BenchmarkTakeScreenChange is the per-chunk ACTIVE_SCREEN read alone.
func BenchmarkTakeScreenChange(b *testing.B) {
	e, err := New(200, 50, -1)
	if err != nil {
		b.Fatal(err)
	}
	defer e.Close()
	b.ReportAllocs()
	for b.Loop() {
		e.TakeScreenChange()
	}
}
