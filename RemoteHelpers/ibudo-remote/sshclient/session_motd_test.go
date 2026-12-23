package sshclient

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// runSessionScript runs the shipped session.sh with /run/motd.dynamic and
// /etc/motd redirected into a temp tree, against a valid fake launcher that
// prints LAUNCHED. It returns the combined output and exit error.
func runSessionScript(t *testing.T, motd, hushlogin bool) (string, error) {
	t.Helper()
	root := t.TempDir()
	home := filepath.Join(root, "home")
	integration := filepath.Join(home, ".ibudo", "shell-integration")
	if err := os.MkdirAll(integration, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(integration, 0700); err != nil {
		t.Fatal(err)
	}
	launcher := "IBUDO_SESSION_BOOTSTRAP_VERSION=3\nprintf 'LAUNCHED\\n'\n"
	if err := os.WriteFile(filepath.Join(integration, "ibudo.session"), []byte(launcher), 0600); err != nil {
		t.Fatal(err)
	}
	if hushlogin {
		if err := os.WriteFile(filepath.Join(home, ".hushlogin"), nil, 0600); err != nil {
			t.Fatal(err)
		}
	}
	dynamic, static := filepath.Join(root, "motd.dynamic"), filepath.Join(root, "motd")
	if motd {
		if err := os.WriteFile(dynamic, []byte("DYNAMIC-MOTD\n"), 0600); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(static, []byte("STATIC-MOTD\n"), 0600); err != nil {
			t.Fatal(err)
		}
	}

	script, err := scripts.ReadFile("scripts/session.sh")
	if err != nil {
		t.Fatal(err)
	}
	text := string(script)
	for from, to := range map[string]string{"/run/motd.dynamic": dynamic, "/etc/motd": static} {
		if !strings.Contains(text, from) {
			t.Fatalf("session.sh no longer references %s", from)
		}
		text = strings.ReplaceAll(text, from, to)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/bin/sh", "-c", text, "sh", strings.Repeat("0", 32))
	cmd.Env = []string{"HOME=" + home, "PATH=" + os.Getenv("PATH")}
	out, err := cmd.CombinedOutput()
	return string(out), err
}

func TestSessionScriptReplaysMotdBeforeLauncher(t *testing.T) {
	t.Parallel()
	out, err := runSessionScript(t, true, false)
	if err != nil {
		t.Fatalf("script failed: %v\n%s", err, out)
	}
	if want := "DYNAMIC-MOTD\nSTATIC-MOTD\nLAUNCHED\n"; out != want {
		t.Fatalf("output = %q, want %q", out, want)
	}
}

func TestSessionScriptHushloginSuppressesMotd(t *testing.T) {
	t.Parallel()
	out, err := runSessionScript(t, true, true)
	if err != nil {
		t.Fatalf("script failed: %v\n%s", err, out)
	}
	if out != "LAUNCHED\n" {
		t.Fatalf("output = %q, want only the launcher output", out)
	}
}

func TestSessionScriptMissingMotdIsSilentAndProceeds(t *testing.T) {
	t.Parallel()
	out, err := runSessionScript(t, false, false)
	if err != nil {
		t.Fatalf("script failed: %v\n%s", err, out)
	}
	if out != "LAUNCHED\n" {
		t.Fatalf("output = %q, want only the launcher output", out)
	}
}
