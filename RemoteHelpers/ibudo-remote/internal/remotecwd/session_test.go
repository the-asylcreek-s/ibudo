package remotecwd

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestManagedSessionPreservesStartupAndClaimsWithoutChannelEnvironment(t *testing.T) {
	for _, fixture := range []struct{ name, shell string }{{"bash", "bash"}, {"system-bash", "/bin/bash"}, {"zsh", "zsh"}} {
		t.Run(fixture.name, func(t *testing.T) {
			shell := filepath.Base(fixture.shell)
			shellPath, err := exec.LookPath(fixture.shell)
			if err != nil {
				t.Skip(err)
			}
			home := t.TempDir()
			reporter := buildSessionReporter(t, home)
			if err := os.MkdirAll(filepath.Join(home, ".ibudo", "shell-integration"), 0700); err != nil {
				t.Fatal(err)
			}
			path := filepath.Join(socketDirectoryFixture(t), "session.sock")
			listener := listenUnixFixture(t, path)
			defer listener.Close()
			events := make(chan Event, 20)
			service := NewService(DefaultNamespace(home), path, func(event Event) bool { events <- event; return true })
			defer service.Close()
			if _, err := service.Configure(fixedChannel); err != nil {
				t.Fatal(err)
			}
			serveReporterConnections(t, listener, service)
			startup := `printf '%s\n' STARTUP >> "$HOME/startup"; set -ax` + "\n"
			if shell == "bash" {
				writeSessionFixture(t, filepath.Join(home, ".bash_profile"), startup+`PROMPT_COMMAND='printf "USERPROMPT\n"'`+"\n")
				writeSessionFixture(t, filepath.Join(home, ".bashrc"), `echo UNEXPECTED_RC`)
				writeSessionFixture(t, filepath.Join(home, ".bash_logout"), `echo LOGOUT >> "$HOME/startup"`)
			} else {
				zdot := filepath.Join(home, "user-zdot")
				if err := os.Mkdir(zdot, 0700); err != nil {
					t.Fatal(err)
				}
				for _, name := range []string{".zshenv", ".zprofile", ".zshrc", ".zlogin", ".zlogout"} {
					writeSessionFixture(t, filepath.Join(zdot, name), `printf '%s\n' `+name+` >> "$HOME/startup"`+"\n")
				}
				writeSessionFixture(t, filepath.Join(zdot, ".zshrc"), startup+`precmd() { printf 'USERPROMPT\n'; }`+"\n")
			}
			configuration := make(map[string][]byte)
			for _, directory := range []string{home, filepath.Join(home, "user-zdot")} {
				for _, name := range []string{".bashrc", ".bash_profile", ".bash_login", ".profile", ".bash_logout", ".zshenv", ".zprofile", ".zshrc", ".zlogin", ".zlogout"} {
					path := filepath.Join(directory, name)
					content, err := os.ReadFile(path)
					if err != nil && !os.IsNotExist(err) {
						t.Fatal(err)
					}
					configuration[path] = content
				}
			}
			rendered, err := RenderSession(reporter)
			if err != nil {
				t.Fatal(err)
			}
			launcher := filepath.Join(home, "session")
			writeSessionFixture(t, launcher, string(rendered))
			channel, _ := ParseChannel(fixedChannel)
			ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
			defer cancel()
			command := exec.CommandContext(ctx, "/bin/sh", launcher, channel.LocatorHex())
			// The scripted input must not compete with the runner's controlling terminal.
			command.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
			command.WaitDelay = time.Second
			command.Env = []string{"HOME=" + home, "SHELL=" + shellPath, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
			if shell == "zsh" {
				command.Env = append(command.Env, "ZDOTDIR="+filepath.Join(home, "user-zdot"))
			}
			command.Stdin = strings.NewReader("umask\ncd /\nenv\nprintf 'DOTDIR=%s\\n' \"${ZDOTDIR-unset}\"\nexit\n")
			output, err := command.CombinedOutput()
			if err != nil {
				t.Fatalf("shell failed: %v: %s", err, output)
			}
			for path, before := range configuration {
				after, err := os.ReadFile(path)
				if before == nil {
					if !os.IsNotExist(err) {
						t.Errorf("startup created user configuration: %s", path)
					}
				} else if err != nil || !bytes.Equal(before, after) {
					t.Errorf("startup changed user configuration: %s", path)
				}
			}
			if bytes.Contains(output, []byte(fixedChannel)) || bytes.Contains(output, []byte("IBUDO_REMOTE_CWD_CHANNEL=")) || bytes.Contains(output, []byte("__ibudo_remote_cwd_channel=")) {
				t.Fatalf("channel exposed: %s", output)
			}
			if !bytes.Contains(output, []byte("USERPROMPT")) || bytes.Contains(output, []byte("UNEXPECTED_RC")) {
				t.Fatalf("startup composition failed: %s", output)
			}
			data, _ := os.ReadFile(filepath.Join(home, "startup"))
			if shell == "zsh" && string(data) != ".zshenv\n.zprofile\nSTARTUP\n.zlogin\n.zlogout\n" {
				t.Fatalf("startup order: %s", data)
			}
			if strings.Count(string(data), "STARTUP") != 1 {
				t.Fatalf("startup count: %s", data)
			}
			if shell == "bash" {
				version, _ := exec.Command(shellPath, "--version").Output()
				expectedLogout := 0
				if strings.Contains(string(version), "version 5.") {
					expectedLogout = 1
				}
				if strings.Count(string(data), "LOGOUT") != expectedLogout {
					t.Fatal("Bash logout behavior did not match the supported startup route")
				}
			}
			if shell == "zsh" && !bytes.Contains(output, []byte("DOTDIR="+filepath.Join(home, "user-zdot"))) {
				t.Fatalf("ZDOTDIR lost: %s", output)
			}
			sawRoot := false
			for len(events) > 0 {
				if (<-events).Path == "/" {
					sawRoot = true
				}
			}
			if !sawRoot {
				t.Fatalf("no cwd report after cd: %s", output)
			}
			entries, _ := filepath.Glob(filepath.Join(home, ".ibudo", "shell-integration", ".session-*"))
			if len(entries) > 0 {
				t.Fatalf("session residue: %v", entries)
			}
		})
	}
}

func writeSessionFixture(t *testing.T, path, content string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(content), 0600); err != nil {
		t.Fatal(err)
	}
}

func buildSessionReporter(t *testing.T, home string) string {
	t.Helper()
	reporter := filepath.Join(home, "ibudo-remote-"+strings.Repeat("a", 64))
	command := exec.Command("go", "build", "-o", reporter, "../../cmd/ibudo-remote")
	if output, err := command.CombinedOutput(); err != nil {
		t.Fatalf("build helper: %v: %s", err, output)
	}
	return reporter
}

func TestManagedSessionMissingReporterFallsBackToUsableShell(t *testing.T) {
	for _, shell := range []string{"bash", "zsh", "sh"} {
		t.Run(shell, func(t *testing.T) {
			shellPath, err := exec.LookPath(shell)
			if err != nil {
				t.Skip(err)
			}
			home := t.TempDir()
			integration := filepath.Join(home, ".ibudo", "shell-integration")
			if err := os.MkdirAll(integration, 0700); err != nil {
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
			command := exec.CommandContext(ctx, "/bin/sh", launcher, "202122232425262728292a2b2c2d2e2f")
			command.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
			command.WaitDelay = time.Second
			command.Env = []string{"HOME=" + home, "PATH=" + os.Getenv("PATH"), "SHELL=" + shellPath, "TERM=dumb", "IBUDO_REMOTE_CWD_CHANNEL=stale-channel"}
			command.Stdin = strings.NewReader("printf 'FALLBACK_READY\\n'\nenv\nexit\n")
			output, err := command.CombinedOutput()
			if err != nil || !bytes.Contains(output, []byte("FALLBACK_READY")) || bytes.Contains(output, []byte("stale-channel")) {
				t.Fatalf("fallback: %v: %s", err, output)
			}
		})
	}
}

func TestManagedSessionWriteFailureRestoresOrdinaryLoginAndCleansTemporaryFiles(t *testing.T) {
	for _, shell := range []string{"bash", "zsh"} {
		for failedWrite := 1; failedWrite <= 6; failedWrite++ {
			t.Run(fmt.Sprintf("%s/write-%d", shell, failedWrite), func(t *testing.T) {
				shellPath, err := exec.LookPath(shell)
				if err != nil {
					t.Skip(err)
				}
				home := t.TempDir()
				integration := filepath.Join(home, ".ibudo", "shell-integration")
				tools := filepath.Join(home, "tools")
				for _, directory := range []string{integration, tools} {
					if err := os.MkdirAll(directory, 0700); err != nil {
						t.Fatal(err)
					}
				}
				failingCat := filepath.Join(tools, "cat")
				writeSessionFixture(t, failingCat, `#!/bin/sh
count=0
[ ! -f "$HOME/write-count" ] || read count < "$HOME/write-count"
count=$((count + 1))
printf '%s\n' "$count" > "$HOME/write-count"
if [ "$count" -eq "$FAIL_WRITE" ]; then
 printf 'partial startup file\n'
 printf 'injected write failure\n' >&2
 exit 1
fi
exec /bin/cat
`)
				if err := os.Chmod(failingCat, 0700); err != nil {
					t.Fatal(err)
				}
				profile := ".bash_profile"
				normalLogin := "shopt -q login_shell && printf 'ORDINARY_%s\\n' LOGIN"
				if shell == "zsh" {
					profile = ".zprofile"
					normalLogin = "[[ ! -o interactive ]] && printf 'ORDINARY_%s\\n' LOGIN"
				}
				writeSessionFixture(t, filepath.Join(home, profile), `printf 'USER_STARTUP\n'; case $(umask) in 0027|027) printf 'ORIGINAL_UMASK\n';; esac`+"\n")
				rendered, err := RenderSession(filepath.Join(home, "ibudo-remote-"+strings.Repeat("a", 64)))
				if err != nil {
					t.Fatal(err)
				}
				launcher := filepath.Join(home, "session")
				writeSessionFixture(t, launcher, string(rendered))
				command := exec.Command("/bin/sh", "-c", `umask 027; exec /bin/sh "$1" "$2"`, "sh", launcher, "202122232425262728292a2b2c2d2e2f")
				command.Env = []string{"HOME=" + home, "SHELL=" + shellPath, "PATH=" + tools + ":" + os.Getenv("PATH"), "TERM=dumb", fmt.Sprintf("FAIL_WRITE=%d", failedWrite)}
				command.Stdin = strings.NewReader(normalLogin + "\nexit 7\n")
				output, err := command.CombinedOutput()
				if err == nil || command.ProcessState.ExitCode() != 7 {
					t.Fatalf("lost shell exit status: %v: %s", err, output)
				}
				for _, expected := range []string{"USER_STARTUP", "ORIGINAL_UMASK", "ORDINARY_LOGIN", "injected write failure"} {
					if !bytes.Contains(output, []byte(expected)) {
						t.Errorf("missing %s: %s", expected, output)
					}
				}
				entries, err := filepath.Glob(filepath.Join(integration, ".session-*"))
				if err != nil || len(entries) != 0 {
					t.Errorf("temporary session residue: %v: %v", entries, err)
				}
			})
		}
	}
}

func TestManagedSessionWaitsBeyondOldClaimLimitAndSharesExpiry(t *testing.T) {
	for _, testCase := range []struct {
		name          string
		delay, budget time.Duration
		expectReport  bool
	}{
		{"late-publication", 9 * time.Second, 15 * time.Second, true},
		{"expired-shared-budget", 3 * time.Second, time.Second, false},
	} {
		t.Run(testCase.name, func(t *testing.T) {
			shell, err := exec.LookPath("bash")
			if err != nil {
				t.Skip(err)
			}
			home := t.TempDir()
			if err := os.MkdirAll(filepath.Join(home, ".ibudo", "shell-integration"), 0700); err != nil {
				t.Fatal(err)
			}
			reporter := buildSessionReporter(t, home)
			path := filepath.Join(socketDirectoryFixture(t), "late.sock")
			listener := listenUnixFixture(t, path)
			defer listener.Close()
			events := make(chan Event, 20)
			service := NewService(DefaultNamespace(home), path, func(event Event) bool { events <- event; return true })
			defer service.Close()
			serveReporterConnections(t, listener, service)
			configured := make(chan error, 1)
			go func() { time.Sleep(testCase.delay); _, err := service.Configure(fixedChannel); configured <- err }()
			rendered, err := RenderSession(reporter)
			if err != nil {
				t.Fatal(err)
			}
			launcher := filepath.Join(home, "session")
			writeSessionFixture(t, launcher, string(rendered))
			channel, _ := ParseChannel(fixedChannel)
			deadline := time.Now().Add(testCase.budget).Unix()
			command := exec.Command("/bin/sh", launcher, channel.LocatorHex(), fmt.Sprint(deadline))
			command.Env = []string{"HOME=" + home, "SHELL=" + shell, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
			command.Stdin = strings.NewReader("cd /\nprintf 'USABLE_%s\\n' SHELL\nexit\n")
			start := time.Now()
			output, err := command.CombinedOutput()
			elapsed := time.Since(start)
			if configureErr := <-configured; configureErr != nil {
				t.Fatal(configureErr)
			}
			if err != nil || !bytes.Contains(output, []byte("USABLE_SHELL")) {
				t.Fatalf("shell failed: %v: %s", err, output)
			}
			if (len(events) > 0) != testCase.expectReport {
				t.Errorf("report received=%v, expected=%v", len(events) > 0, testCase.expectReport)
			}
			if !testCase.expectReport && elapsed > 2*time.Second {
				t.Errorf("claim restarted expired shared budget: %s", elapsed)
			}
		})
	}
}
