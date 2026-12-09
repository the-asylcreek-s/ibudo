package vt

import (
	"bytes"
	"encoding/json"
	"os"
	"syscall"
	"testing"
)

func TestAppearanceDefaultsSurviveColorReset(t *testing.T) {
	a, err := loadAppearance("../../testdata/appearance/appearance.json")
	if err != nil {
		t.Fatal(err)
	}
	reader, writer, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	defer writer.Close()
	fd := int(reader.Fd())
	if err := syscall.SetNonblock(fd, true); err != nil {
		t.Fatal(err)
	}
	e, err := New(80, 24, int(writer.Fd()))
	if err != nil {
		t.Fatal(err)
	}
	defer e.Close()
	if err := e.ApplyAppearance(a); err != nil {
		t.Fatal(err)
	}
	baseline, err := e.Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	// Programs can temporarily alter colors; resets must restore the configured
	// defaults rather than the original lab palette, including after RIS.
	e.Write([]byte("\x1b]10;#000000\a\x1b]11;#000000\a\x1b]12;#000000\a\x1b]4;1;#000000\a"))
	e.Write([]byte("\x1b]110\a\x1b]111\a\x1b]112\a\x1b]104;1\a\x1bc"))
	query := "\x1b]10;?\a\x1b]11;?\a\x1b]12;?\a\x1b]4;1;?\a"
	e.Write([]byte(query))
	var buffer [512]byte
	n, err := syscall.Read(fd, buffer[:])
	if err != nil {
		t.Fatal(err)
	}
	want := "\x1b]10;rgb:ebeb/dbdb/b2b2\a\x1b]11;rgb:1d1d/2020/2121\a\x1b]12;rgb:ebeb/dbdb/b2b2\a\x1b]4;1;rgb:cccc/2424/1d1d\a"
	if string(buffer[:n]) != want {
		t.Fatalf("got %q, want %q", buffer[:n], want)
	}
	after, err := e.Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(baseline, after) {
		t.Fatal("appearance snapshot changed after color reset and RIS")
	}
}

func TestSnapshotRestoresCurrentCursorInsteadOfRendererResetDefault(t *testing.T) {
	a, err := loadAppearance("../../testdata/appearance/appearance.json")
	if err != nil {
		t.Fatal(err)
	}
	a.CursorStyle = "bar"
	a.CursorBlink = true
	cases := []struct{ name, input, want string }{
		{"configured-bar", "", "\x1b[5 q"},
		{"TUI-steady-block", "\x1b[2 q", "\x1b[2 q"},
		{"TUI-blinking-block", "\x1b[1 q", "\x1b[1 q"},
		{"TUI-steady-underline", "\x1b[4 q", "\x1b[4 q"},
		{"TUI-blinking-underline", "\x1b[3 q", "\x1b[3 q"},
		{"TUI-steady-bar", "\x1b[6 q", "\x1b[6 q"},
		{"mode12-disable", "\x1b[?12l", "\x1b[6 q"},
		{"reset-to-configured-bar", "\x1b[2 q\x1b[0 q", "\x1b[5 q"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			source, err := New(80, 24, -1)
			if err != nil {
				t.Fatal(err)
			}
			defer source.Close()
			if err := source.ApplyAppearance(a); err != nil {
				t.Fatal(err)
			}
			source.Write([]byte(tc.input))
			snapshot, err := source.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			// The cursor shape is the last reconstruction output; only the hold's end follows it.
			wantSuffix := tc.want + "\x1b[?2026l"
			if !bytes.HasSuffix(snapshot, []byte(wantSuffix)) {
				t.Fatalf("missing cursor restoration %q, suffix %q", wantSuffix, snapshot[len(snapshot)-30:])
			}
			target, err := New(80, 24, -1)
			if err != nil {
				t.Fatal(err)
			}
			defer target.Close()
			target.Write(snapshot)
			restored, err := target.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.HasSuffix(restored, []byte(wantSuffix)) {
				t.Fatalf("roundtrip cursor suffix %q want %q", restored[len(restored)-30:], wantSuffix)
			}
		})
	}
}

func TestCursorDefaultReconfigureAndApplicationOverride(t *testing.T) {
	for _, token := range []string{"", "cell-foreground", "cell-background"} {
		t.Run(token, func(t *testing.T) {
			a, err := loadAppearance("../../testdata/appearance/appearance.json")
			if err != nil {
				t.Fatal(err)
			}
			source, err := New(80, 24, -1)
			if err != nil {
				t.Fatal(err)
			}
			defer source.Close()
			target, err := New(80, 24, -1)
			if err != nil {
				t.Fatal(err)
			}
			defer target.Close()
			if err = source.ApplyAppearance(a); err != nil {
				t.Fatal(err)
			}
			old, err := source.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			target.Write(old)
			a.Colors["cursor-color"] = token
			if err = a.Validate(); err != nil {
				t.Fatal(err)
			}
			if err = source.ApplyAppearance(a); err != nil {
				t.Fatal(err)
			}
			snapshot, err := source.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Contains(snapshot, []byte("\x1b]112\a")) {
				t.Fatal("missing stale cursor reset")
			}
			target.Write(snapshot)
			replay, err := target.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Contains(replay, []byte("\x1b]112\a")) {
				t.Fatal("replay retained previous cursor RGB")
			}
			source.Write([]byte("\x1b]12;#123456\a"))
			a.Colors["cursor-color"] = "#abcdef"
			if err = source.ApplyAppearance(a); err != nil {
				t.Fatal(err)
			}
			a.Colors["cursor-color"] = token
			if err = source.ApplyAppearance(a); err != nil {
				t.Fatal(err)
			}
			snapshot, err = source.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			if bytes.Contains(snapshot, []byte("\x1b]112\a")) || !bytes.Contains(snapshot, []byte("12;rgb:12/34/56")) {
				t.Fatalf("application cursor override lost: %q", snapshot[:180])
			}
		})
	}
}

func TestDynamicCursorQueriesAndReset(t *testing.T) {
	reader, writer, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	defer writer.Close()
	fd := int(reader.Fd())
	if err = syscall.SetNonblock(fd, true); err != nil {
		t.Fatal(err)
	}
	e, err := New(80, 24, int(writer.Fd()))
	if err != nil {
		t.Fatal(err)
	}
	defer e.Close()
	a, err := loadAppearance("../../testdata/appearance/appearance.json")
	if err != nil {
		t.Fatal(err)
	}
	a.Colors["cursor-color"] = "cell-background"
	if err = e.ApplyAppearance(a); err != nil {
		t.Fatal(err)
	}
	query := func(want string) {
		t.Helper()
		e.Write([]byte("\x1b]12;?\a"))
		var buffer [128]byte
		n, err := syscall.Read(fd, buffer[:])
		if err != nil {
			t.Fatal(err)
		}
		if string(buffer[:n]) != "\x1b]12;rgb:"+want+"\a" {
			t.Fatalf("cursor query: %q", buffer[:n])
		}
	}
	query("ebeb/dbdb/b2b2")
	e.Write([]byte("\x1b]12;#123456\a"))
	query("1212/3434/5656")
	a.Colors["cursor-color"] = "#abcdef"
	if err = e.ApplyAppearance(a); err != nil {
		t.Fatal(err)
	}
	query("1212/3434/5656")
	e.Write([]byte("\x1b]112\a"))
	query("abab/cdcd/efef")
	a.Colors["cursor-color"] = ""
	if err = e.ApplyAppearance(a); err != nil {
		t.Fatal(err)
	}
	query("ebeb/dbdb/b2b2")
}

func TestPaletteSequenceKeepsProgramColors(t *testing.T) {
	reader, writer, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	defer writer.Close()
	e, err := New(80, 24, int(writer.Fd()))
	if err != nil {
		t.Fatal(err)
	}
	defer e.Close()
	a, err := loadAppearance("../../testdata/appearance/appearance.json")
	if err != nil {
		t.Fatal(err)
	}
	if err = e.ApplyAppearance(a); err != nil {
		t.Fatal(err)
	}
	e.Write([]byte("\x1b]4;2;#010203\a"))
	before := e.Palette()
	a.Palette["1"] = "#123456"
	a.Palette["2"] = "#654321"
	if err = e.ApplyAppearance(a); err != nil {
		t.Fatal(err)
	}
	if got, want := string(e.PaletteSequence(before)), "\x1b]4;1;rgb:12/34/56\x1b\\"; got != want {
		t.Fatalf("palette update = %q, want %q", got, want)
	}
}

func loadAppearance(path string) (*Appearance, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var value Appearance
	if err := json.Unmarshal(data, &value); err != nil {
		return nil, err
	}
	if err := value.Validate(); err != nil {
		return nil, err
	}
	return &value, nil
}
