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
// prints LAUNCHED, or the locale when SHOW_LOCALE is set. It returns the combined
// output and exit error.
func runSessionScript(t *testing.T, motd, hushlogin bool, environment ...string) (string, error) {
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
	launcher := "IBUDO_SESSION_BOOTSTRAP_VERSION=3\n" +
		"if [ -n \"${SHOW_LOCALE-}\" ]; then echo \"$LANG|$LC_ALL|$LC_CTYPE\"; else echo LAUNCHED; fi\n"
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
	cmd.Env = append([]string{"HOME=" + home, "PATH=" + os.Getenv("PATH")}, environment...)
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

func TestSessionScriptGivesAHostWithoutALocaleUTF8(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct {
		installed   string
		environment []string
		want        string
	}{
		"nothing set":         {installed: "C.UTF-8|en_US.UTF-8", want: "||C.UTF-8"},
		"older Mac":           {installed: "en_US.UTF-8", want: "||en_US.UTF-8"},
		"no UTF-8 locale":     {installed: "C", want: "||"},
		"LANG from the host":  {installed: "C.UTF-8", environment: []string{"LANG=de_DE.UTF-8"}, want: "de_DE.UTF-8||"},
		"C chosen by a user":  {installed: "C.UTF-8", environment: []string{"LC_ALL=C"}, want: "|C|"},
		"LC_CTYPE was passed": {installed: "C.UTF-8", environment: []string{"LC_CTYPE=en_GB.UTF-8"}, want: "||en_GB.UTF-8"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			bin := t.TempDir()
			locale := "#!/bin/sh\ncase $LC_ALL in " + tc.installed + ") echo UTF-8 ;; *) echo US-ASCII ;; esac\n"
			if err := os.WriteFile(filepath.Join(bin, "locale"), []byte(locale), 0700); err != nil {
				t.Fatal(err)
			}
			environment := append([]string{"SHOW_LOCALE=1", "PATH=" + bin + ":/usr/bin:/bin"}, tc.environment...)
			out, err := runSessionScript(t, false, false, environment...)
			if err != nil || out != tc.want+"\n" {
				t.Fatalf("output = %q, %v, want %q", out, err, tc.want)
			}
		})
	}
}
