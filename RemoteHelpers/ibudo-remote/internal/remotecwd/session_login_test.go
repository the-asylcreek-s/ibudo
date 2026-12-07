package remotecwd

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestManagedBashLoginMatchesNativeStartupAndLogout(t *testing.T) {
	shell, err := exec.LookPath("bash")
	if err != nil {
		t.Skip(err)
	}
	version, _ := exec.Command(shell, "--version").Output()
	if !strings.Contains(string(version), "version 5.") {
		t.Skip("requires Bash 5")
	}
	for _, ending := range []string{"exit 7\n", ""} {
		for _, inherited := range []string{"unset", "empty", "custom", "options", "allexport", "allexport-xtrace"} {
			t.Run(fmt.Sprintf("%s/%q", inherited, ending), func(t *testing.T) {
				home := t.TempDir()
				if inherited == "custom" {
					home = filepath.Join(home, "home-$(printf wrong)")
				}
				if err := os.MkdirAll(filepath.Join(home, ".ibudo", "shell-integration"), 0700); err != nil {
					t.Fatal(err)
				}
				writeSessionFixture(t, filepath.Join(home, ".bash_profile"), `printf 'PROFILE\n' >> "$HOME/startup"
shopt -q login_shell && printf 'PROFILE_LOGIN\n' >> "$HOME/startup"
set -o | sed -n '/^posix/p' >> "$HOME/startup"
printf 'ENV:%s:%s\n' "${ENV+x}" "${ENV-}" >> "$HOME/startup"
printf 'HISTORY:%s\nMAILCHECK:%s\nFLAGS:%s\n' "$HISTFILE" "$MAILCHECK" "$-" >> "$HOME/startup"
shopt -p inherit_errexit >> "$HOME/startup"
export -p | sed -En '/declare -x (ENV|HISTFILE|MAILCHECK)=/p' >> "$HOME/startup"
. "$HOME/.bashrc"
trap 'printf "USER_EXIT:%s\n" "$?" >> "$HOME/startup"' EXIT
`)
				writeSessionFixture(t, filepath.Join(home, ".bashrc"), "printf 'RC\\n' >> \"$HOME/startup\"\nshopt -s extglob\n")
				writeSessionFixture(t, filepath.Join(home, ".bash_logout"), "printf 'LOGOUT\\n' >> \"$HOME/startup\"\n")
				env := []string{"HOME=" + home, "SHELL=" + shell, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
				switch inherited {
				case "empty":
					env = append(env, "ENV=", "HISTFILE=", "MAILCHECK=")
				case "custom":
					env = append(env, "ENV="+home+"/never-source", "HISTFILE="+home+"/custom-history", "MAILCHECK=42")
					writeSessionFixture(t, filepath.Join(home, "never-source"), `printf 'UNEXPECTED_ENV\n' >> "$HOME/startup"`)
					env = append(env, "BASH_ENV="+home+"/never-source")
				case "allexport":
					env = append(env, "SHELLOPTS=allexport")
				case "allexport-xtrace":
					env = append(env, "SHELLOPTS=allexport:xtrace")
				case "options":
					env = append(env, "BASHOPTS=inherit_errexit")
				}
				input := "shopt -q login_shell && printf 'INTERACTIVE_LOGIN\\n' >> \"$HOME/startup\"\nshopt -q extglob && printf 'EXTGLOB\\n' >> \"$HOME/startup\"\n" + ending
				run := func(managed bool) (string, int) {
					ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
					defer cancel()
					command := exec.CommandContext(ctx, shell, "--login", "-i")
					if managed {
						rendered, err := RenderSession(filepath.Join(home, "ibudo-remote-"+strings.Repeat("a", 64)))
						if err != nil {
							t.Fatal(err)
						}
						launcher := filepath.Join(home, "session")
						writeSessionFixture(t, launcher, string(rendered))
						launcherShell := "/bin/sh"
						if strings.HasPrefix(inherited, "allexport") {
							launcherShell, err = exec.LookPath("dash")
							if err != nil {
								t.Skip("dash required to preserve inherited SHELLOPTS")
							}
						}
						command = exec.CommandContext(ctx, launcherShell, launcher, "202122232425262728292a2b2c2d2e2f")
					}
					command.Env = env
					command.Stdin = strings.NewReader(input)
					output, err := command.CombinedOutput()
					if err != nil && command.ProcessState == nil {
						t.Fatalf("shell: %v: %s", err, output)
					}
					trace, err := os.ReadFile(filepath.Join(home, "startup"))
					if err != nil {
						t.Fatalf("startup: %v: %s", err, output)
					}
					if err := os.Remove(filepath.Join(home, "startup")); err != nil {
						t.Fatal(err)
					}
					return string(trace), command.ProcessState.ExitCode()
				}
				native, nativeCode := run(false)
				managed, managedCode := run(true)
				if native != managed || nativeCode != managedCode {
					t.Errorf("native(status %d):\n%smanaged(status %d):\n%s", nativeCode, native, managedCode, managed)
				}
				entries, _ := filepath.Glob(filepath.Join(home, ".ibudo", "shell-integration", ".session-*"))
				if len(entries) > 0 {
					t.Errorf("session residue: %v", entries)
				}
			})
		}
	}
}

func TestManagedBashRetainsLegacyRouteForOldOrIntentionalPOSIX(t *testing.T) {
	t.Parallel()
	modern, err := exec.LookPath("bash")
	if err != nil {
		t.Skip(err)
	}
	for _, testCase := range []struct {
		name, shell string
		environment []string
	}{
		{"apple-bash32", "/bin/bash", nil},
		{"posix-variable", modern, []string{"POSIXLY_CORRECT="}},
		{"posix-shell-option", modern, []string{"SHELLOPTS=posix"}},
	} {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			if _, err := os.Stat(testCase.shell); err != nil {
				t.Skip(err)
			}
			if testCase.name == "apple-bash32" {
				version, _ := exec.Command(testCase.shell, "--version").Output()
				if !strings.Contains(string(version), "version 3.2.") {
					t.Skip("requires Apple Bash3.2")
				}
			} else if exec.Command(testCase.shell, "-c",
				"((BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 4)))").Run() != nil {
				// Stock macOS only has Bash 3.2, which apple-bash32 already covers.
				t.Skip("requires Bash 4.4 or newer")
			}
			home := t.TempDir()
			if err := os.MkdirAll(filepath.Join(home, ".ibudo", "shell-integration"), 0700); err != nil {
				t.Fatal(err)
			}
			writeSessionFixture(t, filepath.Join(home, ".bash_profile"), `printf 'PROFILE\n' >> "$HOME/startup"
shopt -q login_shell || printf 'LEGACY\n' >> "$HOME/startup"
trap 'printf "EXIT\n" >> "$HOME/startup"' EXIT
`)
			writeSessionFixture(t, filepath.Join(home, ".bash_logout"), `printf 'UNEXPECTED_LOGOUT\n' >> "$HOME/startup"`)
			rendered, err := RenderSession(filepath.Join(home, "ibudo-remote-"+strings.Repeat("a", 64)))
			if err != nil {
				t.Fatal(err)
			}
			launcher := filepath.Join(home, "session")
			writeSessionFixture(t, launcher, string(rendered))
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			command := exec.CommandContext(ctx, "/bin/sh", launcher, "202122232425262728292a2b2c2d2e2f")
			command.Env = append([]string{"HOME=" + home, "SHELL=" + testCase.shell, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}, testCase.environment...)
			command.Stdin = strings.NewReader("set -o | sed -n '/^posix/p' > \"$HOME/mode\"\nprintf 'USABLE\\n'\nexit\n")
			output, err := command.CombinedOutput()
			if err != nil || !strings.Contains(string(output), "USABLE") {
				t.Fatalf("shell: %v: %s", err, output)
			}
			trace, _ := os.ReadFile(filepath.Join(home, "startup"))
			expectedTrace := ""
			expectedMode := "on"
			if testCase.name == "apple-bash32" {
				expectedTrace = "PROFILE\nLEGACY\nEXIT\n"
				expectedMode = "off"
			}
			mode, _ := os.ReadFile(filepath.Join(home, "mode"))
			if string(trace) != expectedTrace || strings.Join(strings.Fields(string(mode)), " ") != "posix "+expectedMode {
				t.Fatalf("legacy behavior: %s: mode=%s: %s", trace, mode, output)
			}
		})
	}
}
