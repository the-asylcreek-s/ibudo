package vt

import (
	"bytes"
	"fmt"
	"strings"
	"testing"
)

func TestSnapshotReplayPlacement(t *testing.T) {
	history := ""
	for i := 0; i < 120; i++ {
		history += fmt.Sprintf("HISTORY_%03d\r\n", i)
	}
	for _, fixture := range []struct{ name, input, tail string }{
		{"primary_pending_wrap", strings.Repeat("X", 80) + "\x1b[?1049hALT", "\x1b[?1049lZ"},
		{"pending_wrap", strings.Repeat("X", 80), "Z"},
		{"pending_wrap_wide", strings.Repeat("X", 78) + "界", "Z"},
		{"cursor", "\x1b[2J\x1b[7;13HREPLAY_ANCHOR", "_TAIL"},
		{"history_cursor", history + "\x1b[2J\x1b[7;13HREPLAY_ANCHOR", "_TAIL"},
		{"history_resize", history + "\x1b[2J\x1b[2;1H" + strings.Repeat("wrapped-", 37), "_TAIL"},
		{"history_wrap", history + "\x1b[2J\x1b[2;1H" + strings.Repeat("wrapped-", 37), "_TAIL"},
		{"alternate_primary", history + "\x1b[2J\x1b[7;13HPRIMARY\x1b[?1049h\x1b[2J\x1b[4;9HALTERNATE", "_ALT\x1b[?1049l_PRIMARY"},
		{"origin_margins_tabs", history + "\x1b[2J\x1b[3g\x1b[11G\x1bH\x1b[21G\x1bH\x1b[?69h\x1b[5;70s\x1b[3;20r\x1b[?6h\x1b[4;5HANCHORED", "\tTAIL\r\nNEXT"},
		{"wrap_disabled", history + "\x1b[2J\x1b[?7l\x1b[5;70HANCHORED", "_TAIL"},
	} {
		t.Run(fixture.name, func(t *testing.T) {
			source, err := New(80, 24, -1)
			if err != nil {
				t.Fatal(err)
			}
			defer source.Close()
			restored, err := New(80, 24, -1)
			if err != nil {
				t.Fatal(err)
			}
			defer restored.Close()
			source.Write([]byte(fixture.input))
			if fixture.name == "history_resize" {
				source.Resize(57, 19, 0, 0)
				restored.Resize(57, 19, 0, 0)
			}
			snapshot, err := source.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			restored.Write(snapshot)
			sx, sy := source.CursorPosition()
			rx, ry := restored.CursorPosition()
			if sx != rx || sy != ry {
				t.Fatalf("cursor differs: expected (%d,%d), actual (%d,%d)", sx, sy, rx, ry)
			}
			visible, err := source.VisibleText()
			if err != nil {
				t.Fatal(err)
			}
			replayVisible, err := restored.VisibleText()
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(visible, replayVisible) {
				t.Fatalf("active viewport differs: expected %q actual %q", visible, replayVisible)
			}
			// Idempotent serialization also checks active row placement, history and modes.
			again, err := source.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(snapshot, again) {
				t.Fatal("snapshot mutated canonical state")
			}
			source.Write([]byte(fixture.tail))
			restored.Write([]byte(fixture.tail))
			expected, err := source.ActiveText()
			if err != nil {
				t.Fatal(err)
			}
			actual, err := restored.ActiveText()
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(expected, actual) {
				t.Fatalf("replay text differs after next input\nexpected %q\nactual %q", expected, actual)
			}
			expected, err = source.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			actual, err = restored.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(expected, actual) {
				t.Fatal("replay state differs after next input")
			}
		})
	}
}

func TestSnapshotReplayMultiPageNativeGeometry(t *testing.T) {
	for _, content := range []string{
		"\x1b[2J\x1b[7;13HREPLAY_ANCHOR",
		"\x1b[2J\x1b[2;1HWRAP_START" + strings.Repeat("wrapped-", 137) + "WRAP_END",
		"\x1b[2J\x1b[7;13HPRIMARY\x1b[?1049h\x1b[2J\x1b[4;9HALTERNATE",
	} {
		source, err := New(250, 76, -1)
		if err != nil {
			t.Fatal(err)
		}
		restored, err := New(250, 76, -1)
		if err != nil {
			t.Fatal(err)
		}
		for i := 0; i < 420; i++ {
			source.Write([]byte(fmt.Sprintf("HISTORY_%03d\r\n", i)))
		}
		source.Write([]byte(content))
		snapshot, err := source.Snapshot()
		if err != nil {
			t.Fatal(err)
		}
		restored.Write(snapshot)
		for _, tail := range []string{"", "_TAIL", "\x1b[?1049l_PRIMARY_TAIL"} {
			source.Write([]byte(tail))
			restored.Write([]byte(tail))
			sx, sy := source.CursorPosition()
			rx, ry := restored.CursorPosition()
			if sx != rx || sy != ry {
				t.Fatalf("cursor expected %d,%d actual %d,%d", sx, sy, rx, ry)
			}
			for readIndex, read := range []func(*Emulator) ([]byte, error){(*Emulator).VisibleText, (*Emulator).ActiveText} {
				expected, err := read(source)
				if err != nil {
					t.Fatal(err)
				}
				actual, err := read(restored)
				if err != nil {
					t.Fatal(err)
				}
				if !bytes.Equal(expected, actual) {
					t.Fatalf("multi-page text mismatch reader=%d content=%q after %q", readIndex, content, tail)
				}
			}
		}
		source.Close()
		restored.Close()
	}
}

func TestSnapshotHoldsFrameWithSynchronizedOutput(t *testing.T) {
	for _, fixture := range []struct {
		name, input string
		held        bool
		wantEnds    int
	}{
		{"program_not_holding", "\x1b]2;title\aHELLO\x1b[3;5HWORLD", false, 1},
		{"program_holding", "\x1b]2;title\a\x1b[?2026hHELLO\x1b[3;5HWORLD", true, 0},
	} {
		t.Run(fixture.name, func(t *testing.T) {
			source, err := New(80, 24, -1)
			if err != nil {
				t.Fatal(err)
			}
			defer source.Close()
			restored, err := New(80, 24, -1)
			if err != nil {
				t.Fatal(err)
			}
			defer restored.Close()
			source.Write([]byte(fixture.input))
			snapshot, err := source.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.HasPrefix(snapshot, []byte("\x1bc\x1b[?2026h")) {
				t.Fatalf("snapshot must reset and hold first: %q", snapshot[:16])
			}
			if ends := bytes.Count(snapshot, []byte("\x1b[?2026l")); ends != fixture.wantEnds {
				t.Fatalf("expected %d hold ends, got %d", fixture.wantEnds, ends)
			}
			if end := bytes.Index(snapshot, []byte("\x1b[?2026l")); end >= 0 && end > bytes.Index(snapshot, []byte("\x1b]2;title")) {
				t.Fatal("hold must end before the title sequence")
			}
			restored.Write(snapshot)
			if restored.synchronizedOutput() != fixture.held {
				t.Fatalf("expected restored synchronized output %v", fixture.held)
			}
			expected, err := source.VisibleText()
			if err != nil {
				t.Fatal(err)
			}
			actual, err := restored.VisibleText()
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(expected, actual) {
				t.Fatalf("screen differs: expected %q actual %q", expected, actual)
			}
		})
	}
}
