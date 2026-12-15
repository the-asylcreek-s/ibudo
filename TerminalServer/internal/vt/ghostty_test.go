package vt

import (
	"bytes"
	"fmt"
	"testing"
)

func TestSnapshotPreservesPrimaryAcrossAlternateReconnect(t *testing.T) {
	source, err := New(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	source.Write([]byte("\x1b[20;1HPRIMARY_SENTINEL\r\n\x1b[?1049h\x1b[2J\x1b[HALTERNATE_SENTINEL"))
	data, err := source.Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	restored, err := New(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer restored.Close()
	restored.Write(data)
	active, err := restored.ActiveText()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(active, []byte("ALTERNATE_SENTINEL")) {
		t.Fatal("alternate content lost")
	}
	restored.Write([]byte("\x1b[?1049l"))
	primary, err := restored.ActiveText()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(primary, []byte("PRIMARY_SENTINEL")) {
		t.Fatal("primary screen lost after reconnect then alternate exit")
	}
}
func TestSnapshotContainsParsedStateNotRawTail(t *testing.T) {
	source, err := New(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	source.Write([]byte("ERASED_SENTINEL\r\x1b[2K\x1b[31mVISIBLE_SENTINEL\x1b[0m"))
	data, err := source.Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(data, []byte("ERASED_SENTINEL")) {
		t.Fatal("snapshot contains erased bytes")
	}
	if !bytes.Contains(data, []byte("VISIBLE_SENTINEL")) {
		t.Fatal("snapshot lost visible content")
	}
}

func TestSnapshotReplaysWindowTitle(t *testing.T) {
	source, err := New(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	source.Write([]byte("\x1b]2;project — editor\x07"))
	snapshot, err := source.Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(snapshot, []byte("\x1b]2;project — editor\x07")) {
		t.Fatal("snapshot omitted title")
	}
}

func TestSnapshotKeepsDeepScrollback(t *testing.T) {
	source, err := New(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	for i := 1; i <= 5000; i++ {
		source.Write([]byte(fmt.Sprintf("L%05d\r\n", i)))
	}
	data, err := source.Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	for _, marker := range []string{"L00001", "L02500", "L05000"} {
		if !bytes.Contains(data, []byte(marker)) {
			t.Fatalf("snapshot lost %q", marker)
		}
	}
}

func TestResizePullsHistoryIntoViewport(t *testing.T) {
	e, err := New(5, 2, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer e.Close()
	e.Write([]byte("1A\r\n2B\r\n3C\r\n"))
	e.Resize(4, 4, 8, 16)
	visible, err := e.VisibleText()
	if err != nil {
		t.Fatal(err)
	}
	if got := bytes.Join(bytes.Fields(visible), []byte(" ")); !bytes.Equal(got, []byte("1A 2B 3C")) {
		t.Fatalf("resized viewport = %q, want all three lines", visible)
	}
}

func TestResizeRedrawsWrappedZshPrompt(t *testing.T) {
	const rows = 12
	const history = "previous output"
	const prefix = "┌──(user㉿host)"
	const rightPrompt = "RIGHT"
	const prompt = "\x1b]133;A;cl=line;redraw=1\a" + prefix + "-[/a/long/path/to/project]\r\n\x1b]133;P;k=s\a└─$ \x1b]133;B\a\x1b[K"

	e, err := New(52, rows, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer e.Close()

	const resetAndClear = "\x1b[0m\x1b[27m\x1b[24m\x1b[J"
	e.Write([]byte(history + "\r\n\r" + resetAndClear + prompt + "\x1b[42CRIGHT\x1b[47D\x1b[?2004h"))

	// Replay zsh's SIGWINCH output. The cursor-up sequence uses the
	// previous prompt height, while the right prompt uses the new width.
	for _, step := range []struct {
		cols    int
		up      string
		rprompt string
	}{
		{25, "\x1b[A", "\x1b[15CRIGHT\x1b[20D"},
		{20, "\x1b[A\x1b[A", "\x1b[10CRIGHT\x1b[15D"},
		{52, "\x1b[3A", "\x1b[42CRIGHT\x1b[47D"},
	} {
		e.Resize(step.cols, rows, 0, 0)
		e.Write([]byte("\r\r" + step.up + resetAndClear + prompt + step.rprompt))
		visible, err := e.VisibleText()
		if err != nil {
			t.Fatal(err)
		}
		for _, marker := range []string{history, prefix, rightPrompt, "└─$"} {
			if count := bytes.Count(visible, []byte(marker)); count != 1 {
				t.Errorf("%d columns: found %d copies of %q, want one in %q", step.cols, count, marker, visible)
			}
		}
	}
}

func TestTakeScreenChange(t *testing.T) {
	t.Parallel()
	e, err := New(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer e.Close()
	step := func(input string, wantAlt, wantChanged bool) {
		t.Helper()
		e.Write([]byte(input))
		if alt, changed := e.TakeScreenChange(); alt != wantAlt || changed != wantChanged {
			t.Fatalf("after %q: alt=%v changed=%v, want alt=%v changed=%v", input, alt, changed, wantAlt, wantChanged)
		}
	}
	step("plain output", false, false)
	step("\x1b[?1049h", true, true)
	step("more output", true, false)
	step("\x1b[?1049l", false, true)
	step("plain again", false, false)
}
