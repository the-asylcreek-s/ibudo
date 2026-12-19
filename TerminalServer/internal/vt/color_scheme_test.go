package vt

import (
	"os"
	"syscall"
	"testing"
)

// schemeEmulator returns an emulator whose replies can be drained from the returned function.
func schemeEmulator(t *testing.T) (*Emulator, func() string) {
	t.Helper()
	read, write, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { read.Close(); write.Close() })
	fd := int(read.Fd())
	if err := syscall.SetNonblock(fd, true); err != nil {
		t.Fatal(err)
	}
	e, err := New(80, 24, int(write.Fd()))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(e.Close)
	return e, func() string {
		var got []byte
		for {
			var buffer [512]byte
			n, err := syscall.Read(fd, buffer[:])
			if n > 0 {
				got = append(got, buffer[:n]...)
			}
			if err != nil || n == 0 {
				return string(got)
			}
		}
	}
}

func backgroundAppearance(t *testing.T, background string) *Appearance {
	t.Helper()
	a, err := loadAppearance("../../testdata/appearance/appearance.json")
	if err != nil {
		t.Fatal(err)
	}
	a.Colors["background"] = background
	return a
}

func TestColorSchemeQueryFollowsAppearance(t *testing.T) {
	e, drain := schemeEmulator(t)
	e.Write([]byte("\x1b[?996n"))
	if got := drain(); got != "\x1b[?997;1n" {
		t.Fatalf("default scheme reply = %q, want dark", got)
	}
	if err := e.ApplyAppearance(backgroundAppearance(t, "#fbf1c7")); err != nil {
		t.Fatal(err)
	}
	e.Write([]byte("\x1b[?996n"))
	if got := drain(); got != "\x1b[?997;2n" {
		t.Fatalf("light scheme reply = %q", got)
	}
	if err := e.ApplyAppearance(backgroundAppearance(t, "#1d2021")); err != nil {
		t.Fatal(err)
	}
	e.Write([]byte("\x1b[?996n"))
	if got := drain(); got != "\x1b[?997;1n" {
		t.Fatalf("dark scheme reply = %q", got)
	}
}

func TestReportColorSchemeNeedsMode2031(t *testing.T) {
	e, drain := schemeEmulator(t)
	if err := e.ApplyAppearance(backgroundAppearance(t, "#fbf1c7")); err != nil {
		t.Fatal(err)
	}
	if err := e.ReportColorScheme(); err != nil {
		t.Fatal(err)
	}
	if got := drain(); got != "" {
		t.Fatalf("report without mode 2031 wrote %q", got)
	}
	e.Write([]byte("\x1b[?2031h"))
	if err := e.ReportColorScheme(); err != nil {
		t.Fatal(err)
	}
	if got := drain(); got != "\x1b[?997;2n" {
		t.Fatalf("report = %q, want light", got)
	}
}

// Programs re-query OSC 11 when the report arrives, so the colours must already be the new ones.
func TestColorSchemeReportThenQueryAnswersNewColour(t *testing.T) {
	e, drain := schemeEmulator(t)
	e.Write([]byte("\x1b[?2031h"))
	if err := e.ApplyAppearance(backgroundAppearance(t, "#fbf1c7")); err != nil {
		t.Fatal(err)
	}
	if err := e.ReportColorScheme(); err != nil {
		t.Fatal(err)
	}
	e.Write([]byte("\x1b]11;?\a"))
	if got, want := drain(), "\x1b[?997;2n\x1b]11;rgb:fbfb/f1f1/c7c7\a"; got != want {
		t.Fatalf("replies = %q, want %q", got, want)
	}
}
