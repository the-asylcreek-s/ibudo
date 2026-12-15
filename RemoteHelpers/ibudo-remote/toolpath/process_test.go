package toolpath

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"testing"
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
	resolver := &Resolver{Path: func(context.Context) (string, error) { return "", nil }}
	if runtime.GOOS == "darwin" || runtime.GOOS == "linux" {
		want, err := ProcessExecutable(os.Getpid())
		if err != nil {
			t.Fatal(err)
		}
		if got, err := resolver.Tmux(t.Context(), os.Getpid()); err != nil || got != want {
			t.Fatalf("Tmux = %q (%v), want %q", got, err, want)
		}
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
