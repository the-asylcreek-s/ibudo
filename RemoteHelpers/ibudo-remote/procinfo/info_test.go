package procinfo

import (
	"errors"
	"io/fs"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

func eventually(t *testing.T, what string, condition func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !condition() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(3 * time.Millisecond)
	}
}

func startSleeper(t *testing.T) *exec.Cmd {
	t.Helper()
	cmd := exec.Command("sleep", "30")
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	if err := cmd.Start(); err != nil {
		t.Skip("sleep unavailable")
	}
	t.Cleanup(func() {
		cmd.Process.Kill()
		cmd.Wait()
	})
	return cmd
}

func TestReadSelf(t *testing.T) {
	t.Parallel()
	info, err := Read(os.Getpid())
	if err != nil {
		t.Fatal(err)
	}
	if info.PID != os.Getpid() || info.PPID != os.Getppid() || info.EUID != os.Geteuid() || info.UID != os.Getuid() {
		t.Fatalf("unexpected identity: %+v", info)
	}
	if info.Start == "" || info.Inactive {
		t.Fatalf("unexpected state: %+v", info)
	}
	again, err := Read(os.Getpid())
	if err != nil || again.Start != info.Start {
		t.Fatalf("start not stable: %q then %q (%v)", info.Start, again.Start, err)
	}
}

func TestReadChildAndStop(t *testing.T) {
	t.Parallel()
	child := startSleeper(t)
	pid := child.Process.Pid
	info, err := Read(pid)
	if err != nil {
		t.Fatal(err)
	}
	if info.PPID != os.Getpid() || info.PGID != pid || info.Inactive {
		t.Fatalf("unexpected child: %+v", info)
	}
	if self, _ := Read(os.Getpid()); self.Start == info.Start {
		t.Fatalf("child and parent share start %q", info.Start)
	}
	if err := child.Process.Signal(syscall.SIGSTOP); err != nil {
		t.Fatal(err)
	}
	eventually(t, "stopped child to be inactive", func() bool {
		stopped, err := Read(pid)
		return err == nil && stopped.Inactive
	})
}

func TestReadGoneProcess(t *testing.T) {
	t.Parallel()
	child := startSleeper(t)
	pid := child.Process.Pid
	child.Process.Kill()
	child.Wait()
	if _, err := Read(pid); !errors.Is(err, fs.ErrNotExist) {
		t.Fatalf("got %v, want fs.ErrNotExist", err)
	}
	if _, err := Read(2147483000); !errors.Is(err, fs.ErrNotExist) {
		t.Fatalf("got %v, want fs.ErrNotExist", err)
	}
}

type psRow struct {
	pid, ppid, uid int
	tty, stat      string
}

func psRows(t *testing.T, args ...string) []psRow {
	t.Helper()
	out, err := exec.Command("ps", append(args, "-o", "pid=,ppid=,uid=,tty=,stat=")...).Output()
	if err != nil {
		t.Skip("ps unavailable")
	}
	var rows []psRow
	for _, line := range strings.Split(string(out), "\n") {
		fields := strings.Fields(line)
		if len(fields) != 5 {
			continue
		}
		pid, e1 := strconv.Atoi(fields[0])
		ppid, e2 := strconv.Atoi(fields[1])
		uid, e3 := strconv.Atoi(fields[2])
		if e1 != nil || e2 != nil || e3 != nil {
			continue
		}
		rows = append(rows, psRow{pid, ppid, uid, fields[3], fields[4]})
	}
	return rows
}

// mismatch describes how info differs from ps's view of the same process, or "" if it agrees.
func (row psRow) mismatch(info Info) string {
	var wantTTY uint64
	if row.tty != "?" && row.tty != "??" {
		stat, err := os.Stat("/dev/" + row.tty)
		if err != nil {
			return ""
		}
		wantTTY = uint64(uint32(stat.Sys().(*syscall.Stat_t).Rdev))
	}
	switch {
	case info.PPID != row.ppid:
		return "ppid"
	case info.EUID != row.uid:
		return "uid"
	case info.TTY != wantTTY:
		return "tty"
	case info.Foreground() != strings.Contains(row.stat, "+"):
		return "foreground"
	case info.Inactive != strings.ContainsAny(row.stat, "TZ"):
		return "inactive"
	}
	return ""
}

// Guards the hard-coded kinfo_proc offsets and /proc parsing against what ps reports.
func TestReadMatchesPS(t *testing.T) {
	t.Parallel()
	compared := 0
	for _, row := range psRows(t, "-ax") {
		info, err := Read(row.pid)
		if err != nil {
			continue // exited, or not readable
		}
		if row.mismatch(info) == "" {
			compared++
			continue
		}
		// Processes change state between samples; re-sample this one before failing.
		again := psRows(t, "-p", strconv.Itoa(row.pid))
		info2, err := Read(row.pid)
		if len(again) != 1 || err != nil {
			continue
		}
		if field := again[0].mismatch(info2); field != "" {
			t.Errorf("pid %d: %s differs: procinfo %+v, ps %+v", row.pid, field, info2, again[0])
		}
	}
	if compared < 10 {
		t.Fatalf("compared only %d processes", compared)
	}
}
