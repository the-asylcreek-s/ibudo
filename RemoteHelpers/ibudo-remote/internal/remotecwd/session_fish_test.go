package remotecwd

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"

	"ibudo-remote/fishshell"
)

// runFishBootstrap runs the rendered bootstrap with body as the account's fish.
func runFishBootstrap(t *testing.T, body string) string {
	t.Helper()
	home := t.TempDir()
	shell := filepath.Join(home, "fish")
	if err := os.WriteFile(shell, []byte("#!/bin/sh\n"+body), 0700); err != nil {
		t.Fatal(err)
	}
	script, err := RenderSession(filepath.Join(home, "ibudo-remote-"+strings.Repeat("a", 64)))
	if err != nil {
		t.Fatal(err)
	}
	launcher := filepath.Join(home, "session")
	writeSessionFixture(t, launcher, string(script))
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	command := exec.CommandContext(ctx, "/bin/sh", launcher, anchorLocator, anchorTestDeadline)
	command.Env = []string{
		"HOME=" + home, "SHELL=" + shell, "PATH=/usr/bin:/bin", "TERM=dumb",
		// Otherwise a first run builds completions in the background, still writing at cleanup.
		"FISH_UNIT_TESTS_RUNNING=1",
	}
	command.WaitDelay = time.Second
	output, err := command.CombinedOutput()
	if err != nil {
		t.Fatalf("bootstrap: %v: %s", err, output)
	}
	return string(output)
}

func TestBootstrapStartsFishAsALoginShellWithItsInitCommand(t *testing.T) {
	t.Parallel()
	if got, want := runFishBootstrap(t, `printf '<%s>' "$@"`), "<-l><-C><"+fishshell.Init+">"; got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

func TestFishInitMarksPrompts(t *testing.T) {
	t.Parallel()
	fish, err := exec.LookPath("fish")
	if err != nil {
		t.Skip(err)
	}
	for _, tc := range []struct{ setup, redraw string }{
		{"", "1"},
		{"set -g fish_handle_reflow 0; ", "0"},
		{"set -g fish_handle_reflow false; ", "0"},
	} {
		for _, features := range []string{"", "no-mark-prompt"} {
			output := runFishBootstrap(t, "fish_features="+features+" exec "+shellQuote(fish)+
				` "$@" -c '`+tc.setup+`echo "version=$version"; emit fish_prompt; emit fish_preexec; false; emit fish_postexec'`)
			want := "\x1b]133;A;redraw=" + tc.redraw + "\a"
			if features != "" || !strings.Contains(output, "version=4") {
				want = "\x1b]133;A;redraw=0\a\x1b]133;A;redraw=1\a\x1b]133;C\a\x1b]133;D;1\a"
			}
			if marks := strings.Join(regexp.MustCompile("\x1b\\]133;[^\a]*\a").FindAllString(output, -1), ""); marks != want {
				t.Errorf("%q, features %q: got %q, want marks %q", tc.setup, features, output, want)
			}
		}
	}
}
