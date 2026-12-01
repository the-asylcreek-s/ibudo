package main

import (
	"bytes"
	"encoding/json"
	"os"
	"syscall"
	"testing"
)

func TestAppearanceDefaultsSurviveColorReset(t *testing.T) {
	a, err := loadAppearance("testdata/appearance/appearance.json")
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
	e, err := newEmulator(80, 24, int(writer.Fd()))
	if err != nil {
		t.Fatal(err)
	}
	defer e.close()
	if err := e.applyAppearance(a); err != nil {
		t.Fatal(err)
	}
	baseline, err := e.snapshot()
	if err != nil {
		t.Fatal(err)
	}
	// Programs can temporarily alter colors; resets must restore the configured
	// defaults rather than the original lab palette, including after RIS.
	e.write([]byte("\x1b]10;#000000\a\x1b]11;#000000\a\x1b]12;#000000\a\x1b]4;1;#000000\a"))
	e.write([]byte("\x1b]110\a\x1b]111\a\x1b]112\a\x1b]104;1\a\x1bc"))
	query := "\x1b]10;?\a\x1b]11;?\a\x1b]12;?\a\x1b]4;1;?\a"
	e.write([]byte(query))
	var buffer [512]byte
	n, err := syscall.Read(fd, buffer[:])
	if err != nil {
		t.Fatal(err)
	}
	want := "\x1b]10;rgb:ebeb/dbdb/b2b2\a\x1b]11;rgb:1d1d/2020/2121\a\x1b]12;rgb:ebeb/dbdb/b2b2\a\x1b]4;1;rgb:cccc/2424/1d1d\a"
	if string(buffer[:n]) != want {
		t.Fatalf("got %q, want %q", buffer[:n], want)
	}
	after, err := e.snapshot()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(baseline, after) {
		t.Fatal("appearance snapshot changed after color reset and RIS")
	}
}

func TestSnapshotRestoresCurrentCursorInsteadOfRendererResetDefault(t *testing.T) {
	a, err := loadAppearance("testdata/appearance/appearance.json")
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
			source, err := newEmulator(80, 24, -1)
			if err != nil {
				t.Fatal(err)
			}
			defer source.close()
			if err := source.applyAppearance(a); err != nil {
				t.Fatal(err)
			}
			source.write([]byte(tc.input))
			snapshot, err := source.snapshot()
			if err != nil {
				t.Fatal(err)
			}
			// The cursor shape is the last reconstruction output; only the hold's end follows it.
			wantSuffix := tc.want + "\x1b[?2026l"
			if !bytes.HasSuffix(snapshot, []byte(wantSuffix)) {
				t.Fatalf("missing cursor restoration %q, suffix %q", wantSuffix, snapshot[len(snapshot)-30:])
			}
			target, err := newEmulator(80, 24, -1)
			if err != nil {
				t.Fatal(err)
			}
			defer target.close()
			target.write(snapshot)
			restored, err := target.snapshot()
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
			a, err := loadAppearance("testdata/appearance/appearance.json")
			if err != nil {
				t.Fatal(err)
			}
			source, err := newEmulator(80, 24, -1)
			if err != nil {
				t.Fatal(err)
			}
			defer source.close()
			target, err := newEmulator(80, 24, -1)
			if err != nil {
				t.Fatal(err)
			}
			defer target.close()
			if err = source.applyAppearance(a); err != nil {
				t.Fatal(err)
			}
			old, err := source.snapshot()
			if err != nil {
				t.Fatal(err)
			}
			target.write(old)
			a.Colors["cursor-color"] = token
			if err = a.validate(); err != nil {
				t.Fatal(err)
			}
			if err = source.applyAppearance(a); err != nil {
				t.Fatal(err)
			}
			snapshot, err := source.snapshot()
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Contains(snapshot, []byte("\x1b]112\a")) {
				t.Fatal("missing stale cursor reset")
			}
			target.write(snapshot)
			replay, err := target.snapshot()
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Contains(replay, []byte("\x1b]112\a")) {
				t.Fatal("replay retained previous cursor RGB")
			}
			source.write([]byte("\x1b]12;#123456\a"))
			a.Colors["cursor-color"] = "#abcdef"
			if err = source.applyAppearance(a); err != nil {
				t.Fatal(err)
			}
			a.Colors["cursor-color"] = token
			if err = source.applyAppearance(a); err != nil {
				t.Fatal(err)
			}
			snapshot, err = source.snapshot()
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
	e, err := newEmulator(80, 24, int(writer.Fd()))
	if err != nil {
		t.Fatal(err)
	}
	defer e.close()
	a, err := loadAppearance("testdata/appearance/appearance.json")
	if err != nil {
		t.Fatal(err)
	}
	a.Colors["cursor-color"] = "cell-background"
	if err = e.applyAppearance(a); err != nil {
		t.Fatal(err)
	}
	query := func(want string) {
		t.Helper()
		e.write([]byte("\x1b]12;?\a"))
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
	e.write([]byte("\x1b]12;#123456\a"))
	query("1212/3434/5656")
	a.Colors["cursor-color"] = "#abcdef"
	if err = e.applyAppearance(a); err != nil {
		t.Fatal(err)
	}
	query("1212/3434/5656")
	e.write([]byte("\x1b]112\a"))
	query("abab/cdcd/efef")
	a.Colors["cursor-color"] = ""
	if err = e.applyAppearance(a); err != nil {
		t.Fatal(err)
	}
	query("ebeb/dbdb/b2b2")
}

func TestConfigureUpdatesAttachedCursorWithoutReplacingProcess(t *testing.T) {
	s := testServer(t)
	a, err := loadAppearance("testdata/appearance/appearance.json")
	if err != nil {
		t.Fatal(err)
	}
	first, second := connectTest(t, s), connectTest(t, s)
	attach := request{Op: "attach", Backend: "ghostty", TerminalID: "cursor", Appearance: a}
	first.send(t, attach)
	before := first.kind(t, "snapshot")
	second.send(t, attach)
	second.kind(t, "snapshot")
	a.Colors["cursor-color"] = "cell-foreground"
	first.send(t, request{Op: "configure", Appearance: a})
	for _, c := range []*wireClient{first, second} {
		update := c.until(t, func(e event) bool { return e.Type == "output" && bytes.Equal(e.Data, []byte("\x1b]112\a")) })
		if update.PID != before.PID || update.Sequence <= before.Sequence {
			t.Fatalf("configuration update lost identity/order: %+v", update)
		}
	}
}

func loadAppearance(path string) (*appearance, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var value appearance
	if err := json.Unmarshal(data, &value); err != nil {
		return nil, err
	}
	if err := value.validate(); err != nil {
		return nil, err
	}
	return &value, nil
}
