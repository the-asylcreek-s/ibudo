package vt

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"regexp"
	"strings"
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
	// An empty want means the viewer keeps its own configured cursor.
	cases := []struct{ name, input, want string }{
		{"configured-bar", "", ""},
		{"TUI-steady-block", "\x1b[2 q", "\x1b[2 q"},
		{"TUI-blinking-block", "\x1b[1 q", "\x1b[1 q"},
		{"TUI-steady-underline", "\x1b[4 q", "\x1b[4 q"},
		{"TUI-blinking-underline", "\x1b[3 q", "\x1b[3 q"},
		{"TUI-steady-bar", "\x1b[6 q", "\x1b[6 q"},
		{"mode12-disable", "\x1b[?12l", "\x1b[?12l"},
		{"reset-to-configured-bar", "\x1b[2 q\x1b[0 q", ""},
	}
	decscusr := regexp.MustCompile(`\x1b\[\d+ q`)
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
			check := func(label string, snapshot []byte) {
				t.Helper()
				// The cursor tail is the last reconstruction output; only the hold's end follows it.
				if !bytes.HasSuffix(snapshot, []byte(tc.want+"\x1b[?2026l")) {
					t.Fatalf("%s: missing cursor restoration %q, suffix %q", label, tc.want, snapshot[len(snapshot)-30:])
				}
				if tc.want == "\x1b[?12l" && decscusr.Match(snapshot) {
					t.Fatalf("%s: blink-only change replayed a cursor shape: %q", label, snapshot)
				}
				if tc.want == "" && decscusr.Match(snapshot) {
					t.Fatalf("%s: configured cursor replayed a cursor shape: %q", label, snapshot)
				}
			}
			check("snapshot", snapshot)
			// The target shares the source's blink default, as a viewer with the same configuration does.
			target, err := New(80, 24, -1)
			if err != nil {
				t.Fatal(err)
			}
			defer target.Close()
			if err := target.ApplyAppearance(a); err != nil {
				t.Fatal(err)
			}
			target.Write(snapshot)
			restored, err := target.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			check("roundtrip", restored)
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
			if !bytes.Contains(snapshot, []byte("\x1b]112\x1b\\")) {
				t.Fatal("missing stale cursor reset")
			}
			target.Write(snapshot)
			replay, err := target.Snapshot()
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Contains(replay, []byte("\x1b]112\x1b\\")) {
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
			if bytes.Contains(snapshot, []byte("\x1b]112\x1b\\")) || !bytes.Contains(snapshot, []byte("12;rgb:12/34/56")) {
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

func appliedEmulator(t *testing.T, fd int) *Emulator {
	t.Helper()
	return appliedEmulatorWith(t, fd, func(*Appearance) {})
}

func appliedEmulatorWith(t *testing.T, fd int, mutate func(*Appearance)) *Emulator {
	t.Helper()
	e, err := New(80, 24, fd)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(e.Close)
	a, err := loadAppearance("../../testdata/appearance/appearance.json")
	if err != nil {
		t.Fatal(err)
	}
	mutate(a)
	if err := e.ApplyAppearance(a); err != nil {
		t.Fatal(err)
	}
	return e
}

func mustSnapshot(t *testing.T, e *Emulator) string {
	t.Helper()
	snapshot, err := e.Snapshot()
	if err != nil {
		t.Fatal(err)
	}
	return string(snapshot)
}

func TestSnapshotPaletteOnlyProgramSet(t *testing.T) {
	e := appliedEmulator(t, -1)
	if got := strings.Count(mustSnapshot(t, e), "\x1b]4;"); got != 0 {
		t.Fatalf("appearance alone replayed %d palette entries", got)
	}
	e.Write([]byte("\x1b]4;5;#010203\a"))
	snapshot := mustSnapshot(t, e)
	if strings.Count(snapshot, "\x1b]4;") != 1 || !strings.Contains(snapshot, "\x1b]4;5;rgb:01/02/03\x1b\\") {
		t.Fatalf("want exactly entry 5: %q", snapshot)
	}
	// A program entry equal to the configured colour is still program state.
	e2 := appliedEmulator(t, -1)
	def := e2.Palette()[5]
	e2.Write([]byte(fmt.Sprintf("\x1b]4;5;#%02x%02x%02x\a", def[0], def[1], def[2])))
	want := fmt.Sprintf("\x1b]4;5;rgb:%02x/%02x/%02x\x1b\\", def[0], def[1], def[2])
	snapshot = mustSnapshot(t, e2)
	if strings.Count(snapshot, "\x1b]4;") != 1 || !strings.Contains(snapshot, want) {
		t.Fatalf("entry set to its default RGB lost: %q", snapshot)
	}
	e2.Write([]byte("\x1b]104;5\a"))
	if got := strings.Count(mustSnapshot(t, e2), "\x1b]4;"); got != 0 {
		t.Fatalf("reset entry still replayed (%d)", got)
	}
}

func TestSnapshotDynamicColors(t *testing.T) {
	e := appliedEmulator(t, -1)
	fresh := mustSnapshot(t, e)
	for _, want := range []string{"\x1b]110\x1b\\", "\x1b]111\x1b\\", "\x1b]112\x1b\\"} {
		if !strings.Contains(fresh, want) {
			t.Fatalf("fresh snapshot missing %q", want)
		}
	}
	for _, unwanted := range []string{"\x1b]10;", "\x1b]11;", "\x1b]12;", "rgb:eb/db/b2", "rgb:1d/20/21"} {
		if strings.Contains(fresh, unwanted) {
			t.Fatalf("fresh snapshot leaks server appearance %q", unwanted)
		}
	}
	e.Write([]byte("\x1b]10;#010203\a\x1b]11;#040506\a\x1b]12;#070809\a"))
	set := mustSnapshot(t, e)
	for _, want := range []string{"\x1b]10;rgb:01/02/03\x1b\\", "\x1b]11;rgb:04/05/06\x1b\\", "\x1b]12;rgb:07/08/09\x1b\\"} {
		if !strings.Contains(set, want) {
			t.Fatalf("program colour snapshot missing %q", want)
		}
	}
	for _, unwanted := range []string{"\x1b]110", "\x1b]111", "\x1b]112"} {
		if strings.Contains(set, unwanted) {
			t.Fatalf("program colour snapshot still resets: %q", unwanted)
		}
	}
	if strings.Contains(set, "rgb:eb/db/b2") || strings.Contains(set, "rgb:1d/20/21") {
		t.Fatal("program colour snapshot leaks server appearance")
	}
}

func TestSnapshotReplayLeavesViewerDefaults(t *testing.T) {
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
	// The viewer's own theme differs from the source's.
	viewer := appliedEmulatorWith(t, int(writer.Fd()), func(a *Appearance) {
		a.Colors["foreground"] = "#112233"
	})
	viewer.Write([]byte("\x1b]10;#ffffff\a"))
	source := appliedEmulator(t, -1)
	viewer.Write([]byte(mustSnapshot(t, source)))
	viewer.Write([]byte("\x1b]10;?\a"))
	var buffer [128]byte
	n, err := syscall.Read(fd, buffer[:])
	if err != nil {
		t.Fatal(err)
	}
	if got, want := string(buffer[:n]), "\x1b]10;rgb:1111/2222/3333\a"; got != want {
		t.Fatalf("viewer foreground after replay = %q, want %q", got, want)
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

func TestReapplyingAppearanceKeepsProgramColorsOutOfDefaults(t *testing.T) {
	// Entry 200 is outside the appearance, so only the emulator's default covers it.
	e := appliedEmulator(t, -1)
	configured := e.Palette()[200]
	e.Write([]byte("\x1b]4;200;#010203\a"))
	a, err := loadAppearance("../../testdata/appearance/appearance.json")
	if err != nil {
		t.Fatal(err)
	}
	if err := e.ApplyAppearance(a); err != nil {
		t.Fatal(err)
	}
	if got := e.Palette()[200]; got != [3]byte{1, 2, 3} {
		t.Fatalf("reapply replaced the program color: %v", got)
	}
	e.Write([]byte("\x1b]104;200\a"))
	if got := e.Palette()[200]; got != configured {
		t.Fatalf("reset restored %v, want configured %v", got, configured)
	}
}
