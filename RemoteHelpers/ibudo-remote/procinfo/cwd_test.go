package procinfo

import (
	"errors"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"testing"
)

func TestParseCwdLink(t *testing.T) {
	t.Parallel()
	if got, err := parseCwdLink("/srv/app"); got != "/srv/app" || err != nil {
		t.Fatalf("live link = %q, %v", got, err)
	}
	if _, err := parseCwdLink("/srv/app (deleted)"); !errors.Is(err, ErrCWDDeleted) {
		t.Fatalf("deleted link err = %v", err)
	}
}

func TestCwdOfAChildThenItsDirectoryIsRemoved(t *testing.T) {
	t.Parallel()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command("sleep", "30")
	cmd.Dir = dir
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	if err := cmd.Start(); err != nil {
		t.Skip("sleep unavailable")
	}
	t.Cleanup(func() {
		cmd.Process.Kill()
		cmd.Wait()
	})
	// The child may still be in fork/exec, where it already has its directory.
	got, err := Cwd(cmd.Process.Pid)
	if err != nil {
		t.Fatal(err)
	}
	if resolved, err := filepath.EvalSymlinks(got); err != nil || resolved != dir {
		t.Fatalf("Cwd = %q (%v), want %q", got, err, dir)
	}
	if err := os.Remove(dir); err != nil {
		t.Fatal(err)
	}
	if got, err := Cwd(cmd.Process.Pid); !errors.Is(err, ErrCWDDeleted) {
		t.Fatalf("after removal Cwd = %q, %v; want ErrCWDDeleted", got, err)
	}
}

func TestCwdOfGoneProcess(t *testing.T) {
	t.Parallel()
	if _, err := Cwd(0); !errors.Is(err, fs.ErrNotExist) {
		t.Fatalf("pid 0: %v", err)
	}
}
