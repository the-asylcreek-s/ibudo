package sshclient

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// A helper update rewrites ibudo.session a moment after the session starts;
// the previous version-3 launcher must not win that race.
func TestSessionCommandWaitsForTheBundledHelperLauncher(t *testing.T) {
	home := t.TempDir()
	integration := filepath.Join(home, ".ibudo", "shell-integration")
	if err := os.MkdirAll(integration, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(integration, 0700); err != nil {
		t.Fatal(err)
	}
	install := func(digest, label string) {
		t.Helper()
		launcher := "IBUDO_SESSION_BOOTSTRAP_VERSION=3\nreporter='/home/u/.ibudo/bin/ibudo-remote-" + digest + "'\nprintf '" + label + ":%s\\n' \"$1\"\n"
		temp := filepath.Join(integration, ".ibudo.session.tmp")
		if err := os.WriteFile(temp, []byte(launcher), 0600); err != nil {
			t.Fatal(err)
		}
		if err := os.Rename(temp, filepath.Join(integration, "ibudo.session")); err != nil {
			t.Fatal(err)
		}
	}
	install(strings.Repeat("a", 64), "STALE")
	// An upload in flight keeps the launcher waiting past its 3 second idle allowance.
	upload := filepath.Join(home, ".ibudo", "bin", "ibudo-remote", "1.0", "linux-amd64", "ibudo-upload-1")
	if err := os.MkdirAll(filepath.Dir(upload), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(upload, nil, 0600); err != nil {
		t.Fatal(err)
	}
	command := exec.Command("/bin/sh", "-c", SessionCommand("locator", strings.Repeat("b", 64)))
	command.Env = []string{"HOME=" + home, "SHELL=/bin/sh", "PATH=/usr/bin:/bin"}
	var output strings.Builder
	command.Stdout, command.Stderr = &output, &output
	if err := command.Start(); err != nil {
		t.Fatal(err)
	}
	time.Sleep(5 * time.Second)
	if err := os.Remove(upload); err != nil {
		t.Fatal(err)
	}
	install(strings.Repeat("b", 64), "CURRENT")
	if err := command.Wait(); err != nil {
		t.Fatalf("session: %v: %q", err, output.String())
	}
	if got := output.String(); got != "CURRENT:locator\n" {
		t.Fatalf("output=%q", got)
	}
}
