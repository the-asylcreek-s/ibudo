package toolpath

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
	"time"
)

func TestProcessExecutableOfCurrentProcess(t *testing.T) {
	t.Parallel()
	if runtime.GOOS != "darwin" && runtime.GOOS != "linux" {
		t.Skip("process executables are only read on darwin and linux")
	}
	want, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	want, err = filepath.EvalSymlinks(want)
	if err != nil {
		t.Fatal(err)
	}
	got, err := ProcessExecutable(os.Getpid())
	if err != nil {
		t.Fatal(err)
	}
	if got, err = filepath.EvalSymlinks(got); err != nil || got != want {
		t.Fatalf("ProcessExecutable = %q (%v), want %q", got, err, want)
	}
}

func TestProcessExecutableRejectsInvalidAndDeadPIDs(t *testing.T) {
	t.Parallel()
	// PID_MAX on Linux is at most 2^22 and macOS stops at 99999.
	for _, pid := range []int{-1, 0, 1 << 30} {
		if path, err := ProcessExecutable(pid); err == nil {
			t.Errorf("ProcessExecutable(%d) = %q, want an error", pid, path)
		}
	}
}

func TestTmuxPrefersServerBinaryOverPath(t *testing.T) {
	t.Parallel()
	if runtime.GOOS != "darwin" && runtime.GOOS != "linux" {
		t.Skip("process executables are only read on darwin and linux")
	}
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(self)
	if err != nil {
		t.Fatal(err)
	}
	// A copy of this test binary named tmux stands in for a tmux server.
	server := filepath.Join(t.TempDir(), "tmux")
	if err := os.WriteFile(server, data, 0o755); err != nil {
		t.Fatal(err)
	}
	command := exec.Command(server, "-test.run=^TestTmuxServerStandIn$")
	command.Env = append(os.Environ(), "IBUDO_TMUX_STAND_IN=1")
	if err := command.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = command.Process.Kill(); _ = command.Wait() })
	want, err := filepath.EvalSymlinks(server)
	if err != nil {
		t.Fatal(err)
	}
	// Right after fork the child still runs this test binary; wait for its exec.
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(2 * time.Millisecond) {
		if path, err := ProcessExecutable(command.Process.Pid); err == nil && filepath.Base(path) == "tmux" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("tmux stand-in never started")
		}
	}
	resolver := &Resolver{Path: func(context.Context) (string, error) { return "", nil }}
	got, err := resolver.Tmux(t.Context(), command.Process.Pid)
	if err == nil {
		got, err = filepath.EvalSymlinks(got)
	}
	if err != nil || got != want {
		t.Fatalf("Tmux = %q (%v), want %q", got, err, want)
	}
}

func TestProcessExecutableResolvesSymlinkItWasStartedThrough(t *testing.T) {
	t.Parallel()
	if runtime.GOOS != "darwin" && runtime.GOOS != "linux" {
		t.Skip("process executables are only read on darwin and linux")
	}
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(self)
	if err != nil {
		t.Fatal(err)
	}
	directory := t.TempDir()
	target := filepath.Join(directory, "versioned-tmux")
	if err := os.WriteFile(target, data, 0o755); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(directory, "tmux")
	if err := os.Symlink(target, link); err != nil {
		t.Fatal(err)
	}
	command := exec.Command(link, "-test.run=^TestTmuxServerStandIn$")
	command.Env = append(os.Environ(), "IBUDO_TMUX_STAND_IN=1")
	if err := command.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = command.Process.Kill(); _ = command.Wait() })
	want, err := filepath.EvalSymlinks(target)
	if err != nil {
		t.Fatal(err)
	}
	// Right after fork the child still runs this test binary; wait for its exec.
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(2 * time.Millisecond) {
		if path, err := ProcessExecutable(command.Process.Pid); err == nil && filepath.Base(path) == "versioned-tmux" {
			if got, err := filepath.EvalSymlinks(path); err != nil || got != want {
				t.Fatalf("ProcessExecutable = %q (%v), want the symlink target %q", path, err, want)
			}
			return
		}
		if time.Now().After(deadline) {
			t.Fatal("stand-in never resolved to the symlink target")
		}
	}
}

func TestTmuxIgnoresServerPIDOfAnotherProgram(t *testing.T) {
	t.Parallel()
	directory := t.TempDir()
	tmux := filepath.Join(directory, "tmux")
	if err := os.WriteFile(tmux, []byte("#!/bin/sh\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	resolver := &Resolver{Path: func(context.Context) (string, error) { return directory, nil }}
	// The test binary is not tmux, as after the server exited and its PID was reused.
	if got, err := resolver.Tmux(t.Context(), os.Getpid()); err != nil || got != tmux {
		t.Fatalf("Tmux = %q (%v), want %q", got, err, tmux)
	}
}

func TestTmuxFallsBackToResolverWithoutServerPID(t *testing.T) {
	t.Parallel()
	directory := t.TempDir()
	tmux := filepath.Join(directory, "tmux")
	if err := os.WriteFile(tmux, []byte("#!/bin/sh\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	resolver := &Resolver{Path: func(context.Context) (string, error) { return directory, nil }}
	// 0 means unknown; 1<<30 names no process.
	for _, pid := range []int{0, 1 << 30} {
		if got, err := resolver.Tmux(t.Context(), pid); err != nil || got != tmux {
			t.Errorf("Tmux(%d) = %q (%v), want %q", pid, got, err, tmux)
		}
	}
}

// TestTmuxServerStandIn only idles, as the process TestTmuxPrefersServerBinaryOverPath resolves.
func TestTmuxServerStandIn(t *testing.T) {
	if os.Getenv("IBUDO_TMUX_STAND_IN") != "1" {
		t.Skip("helper process only")
	}
	time.Sleep(30 * time.Second)
}
