package remotecwd

import (
	"bytes"
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

const anchorTestDeadline = "4102444800" // far in the future; the bootstrap caps it itself

// runAnchorBootstrap runs the rendered bootstrap with a fake shell and a fake reporter that
// records its arguments. It returns the bootstrap pid and the arguments the reporter saw (nil if
// it never ran).
func runAnchorBootstrap(t *testing.T, shellName string, reporterMode os.FileMode, withReporter bool) (output []byte, pid int, arguments []string) {
	t.Helper()
	home := t.TempDir()
	if err := os.MkdirAll(filepath.Join(home, ".ibudo", "shell-integration"), 0700); err != nil {
		t.Fatal(err)
	}
	tools := filepath.Join(home, "tools")
	if err := os.Mkdir(tools, 0700); err != nil {
		t.Fatal(err)
	}
	shell := filepath.Join(tools, shellName)
	writeSessionFixture(t, shell, "#!/bin/sh\nprintf 'FAKE_SHELL_RAN\\n'\nexit 0\n")
	if err := os.Chmod(shell, 0700); err != nil {
		t.Fatal(err)
	}
	reporter := filepath.Join(home, "ibudo-remote-"+strings.Repeat("a", 64))
	if withReporter {
		writeSessionFixture(t, reporter, "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$HOME/anchor-args.tmp\" && mv \"$HOME/anchor-args.tmp\" \"$HOME/anchor-args\"\n")
		if err := os.Chmod(reporter, reporterMode); err != nil {
			t.Fatal(err)
		}
	}
	script, err := RenderSession(reporter)
	if err != nil {
		t.Fatal(err)
	}
	launcher := filepath.Join(home, "session")
	writeSessionFixture(t, launcher, string(script))
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	command := exec.CommandContext(ctx, "/bin/sh", launcher, anchorLocator, anchorTestDeadline)
	command.Env = []string{"HOME=" + home, "SHELL=" + shell, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
	command.Stdin = strings.NewReader("exit\n")
	var buffer bytes.Buffer
	command.Stdout, command.Stderr = &buffer, &buffer
	command.WaitDelay = time.Second
	if err := command.Start(); err != nil {
		t.Fatal(err)
	}
	pid = command.Process.Pid
	if err := command.Wait(); err != nil {
		t.Fatalf("bootstrap failed: %v: %s", err, buffer.Bytes())
	}
	if withReporter && reporterMode&0100 != 0 {
		path := filepath.Join(home, "anchor-args")
		eventuallyAnchor(t, "the anchor reporter to run", func() bool { _, err := os.Stat(path); return err == nil })
		data, _ := os.ReadFile(path)
		arguments = strings.Split(strings.TrimSuffix(string(data), "\n"), "\n")
	}
	return buffer.Bytes(), pid, arguments
}

func TestBootstrapStartsAnAnchorForEveryShellKind(t *testing.T) {
	t.Parallel()
	for _, shell := range []string{"fish", "sh", "bash", "zsh"} {
		t.Run(shell, func(t *testing.T) {
			t.Parallel()
			output, pid, arguments := runAnchorBootstrap(t, shell, 0700, true)
			if !bytes.Contains(output, []byte("FAKE_SHELL_RAN")) {
				t.Fatalf("shell did not start: %s", output)
			}
			// The reporter is called as `internal-shell-anchor <locator> <deadline> <pid>`.
			if len(arguments) != 4 || arguments[0] != "internal-shell-anchor" || arguments[1] != anchorLocator || arguments[2] != anchorTestDeadline || arguments[3] != strconv.Itoa(pid) {
				t.Fatalf("reporter arguments %q, bootstrap pid %d", arguments, pid)
			}
		})
	}
}

func TestBootstrapStartsTheShellWhenTheReporterCannotRun(t *testing.T) {
	t.Parallel()
	for name, test := range map[string]struct {
		mode os.FileMode
		have bool
	}{"missing": {0, false}, "not executable": {0600, true}} {
		for _, shell := range []string{"fish", "bash", "zsh"} {
			t.Run(name+"/"+shell, func(t *testing.T) {
				t.Parallel()
				output, _, arguments := runAnchorBootstrap(t, shell, test.mode, test.have)
				if !bytes.Contains(output, []byte("FAKE_SHELL_RAN")) || arguments != nil {
					t.Fatalf("output=%q arguments=%q", output, arguments)
				}
			})
		}
	}
}

func TestBootstrapAnchorLineSitsRightBeforeShellSelection(t *testing.T) {
	t.Parallel()
	script, err := RenderSession("/home/u/ibudo-remote-" + strings.Repeat("a", 64))
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(string(script), "\n")
	var anchorLines []int
	for index, line := range lines {
		if strings.Contains(line, "internal-shell-anchor") {
			anchorLines = append(anchorLines, index)
		}
	}
	if len(anchorLines) != 1 || !strings.HasPrefix(lines[anchorLines[0]+1], "case ${SHELL-} in") || lines[0] != "IBUDO_SESSION_BOOTSTRAP_VERSION=3" {
		t.Fatalf("anchor lines %v in:\n%s", anchorLines, script)
	}
	expected := `[ -x '/home/u/ibudo-remote-` + strings.Repeat("a", 64) + `' ] && ( env -i HOME="$HOME" PATH=/usr/bin:/bin '/home/u/ibudo-remote-` + strings.Repeat("a", 64) + `' internal-shell-anchor "${1-}" "${2-}" "$$" </dev/null >/dev/null 2>&1 & )`
	if lines[anchorLines[0]] != expected {
		t.Fatalf("anchor line %q", lines[anchorLines[0]])
	}
}
