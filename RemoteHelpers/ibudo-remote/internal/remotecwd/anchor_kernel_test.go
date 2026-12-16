package remotecwd

import (
	"bufio"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"testing"
	"time"

	"ibudo-remote/procinfo"
)

var anchorMarker = regexp.MustCompile(`ANCHOR=(\d+)`)

// ptyShell runs an interactive bash on a pseudo-terminal, as the pane's session leader, and
// returns its pid and a function that types a line into it.
func ptyShell(t *testing.T) (int, func(string)) {
	t.Helper()
	if _, err := exec.LookPath("python3"); err != nil {
		t.Skip("python3 unavailable")
	}
	if _, err := exec.LookPath("bash"); err != nil {
		t.Skip("bash unavailable")
	}
	command := exec.Command("python3", "-c", ptySpawn, "bash", "--noprofile", "--norc", "-i")
	command.Env = []string{"HOME=" + t.TempDir(), "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
	input, err := command.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	output, err := command.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := command.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		input.Close()
		command.Process.Kill()
		command.Wait()
	})
	pids := make(chan int, 1)
	go func() {
		scanner := bufio.NewScanner(output)
		for scanner.Scan() {
			if match := anchorMarker.FindStringSubmatch(scanner.Text()); match != nil {
				pid, _ := strconv.Atoi(match[1])
				select {
				case pids <- pid:
				default:
				}
			}
		}
	}()
	typeLine := func(line string) { _, _ = input.Write([]byte(line + "\n")) }
	typeLine("echo ANCHOR=$$")
	select {
	case pid := <-pids:
		return pid, typeLine
	case <-time.After(10 * time.Second):
		t.Fatal("shell did not report its pid")
		return 0, nil
	}
}

func TestForegroundFollowsTheRealTerminalForegroundGroup(t *testing.T) {
	t.Parallel()
	shellPID, typeLine := ptyShell(t)
	store := newAnchorStore(DefaultNamespace(t.TempDir()))
	shell, err := procinfo.Read(shellPID)
	if err != nil {
		t.Fatal(err)
	}
	if !validAnchorProcess(shell) {
		t.Fatalf("session leader is not a valid anchor: %+v", shell)
	}
	if err := store.register(anchorLocator, shell); err != nil {
		t.Fatal(err)
	}
	if got, err := store.foreground(anchorLocator); err != nil || got.PID != shellPID {
		t.Fatalf("idle prompt: %+v %v", got, err)
	}
	typeLine("sleep 30")
	var sleeper procinfo.Info
	// Between fork and exec the job is still a bash child of the shell, so wait for the exec.
	eventuallyAnchor(t, "sleep to become the foreground process", func() bool {
		got, err := store.foreground(anchorLocator)
		sleeper = got
		if err != nil || got.PID == shellPID {
			return false
		}
		executable, err := procinfo.Executable(got.PID)
		return err == nil && filepath.Base(executable) == "sleep"
	})
	if sleeper.PPID != shellPID || sleeper.TTY != shell.TTY {
		t.Fatalf("unexpected foreground %+v", sleeper)
	}
	if process := NewForegroundProcess(sleeper); filepath.Base(process.Executable) != "sleep" || process.PID != sleeper.PID {
		t.Fatalf("wire form %+v", process)
	}
}
