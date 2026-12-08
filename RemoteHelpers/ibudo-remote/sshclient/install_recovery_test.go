package sshclient

import (
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

const recoveryDigest = "1111111111111111111111111111111111111111111111111111111111111111"

// integrationHome installs a fake helper that passes the self-check and
// renders the shell integration, as integration.sh expects.
func integrationHome(t *testing.T) string {
	t.Helper()
	home := t.TempDir()
	directory := filepath.Join(home, ".ibudo", "bin", "ibudo-remote", "test", "linux-amd64")
	if err := os.MkdirAll(directory, 0700); err != nil {
		t.Fatal(err)
	}
	helper := "#!/bin/sh\ncase $1 in\n self-check) printf 'SELF\\n' ;;\n internal-render-shell-integration) cat >/dev/null; printf 'rendered\\n' ;;\n *) exit 1 ;;\nesac\n"
	if err := os.WriteFile(filepath.Join(directory, "ibudo-remote"), []byte(helper), 0755); err != nil {
		t.Fatal(err)
	}
	return home
}

func runIntegration(t *testing.T, home string) error {
	t.Helper()
	command := exec.Command("/bin/sh", "-c", ScriptCommand("integration", "test", "linux-amd64", recoveryDigest, "SELF", strings.Repeat("e", 32)))
	command.Env = []string{"HOME=" + home, "PATH=/usr/bin:/bin"}
	output, err := command.CombinedOutput()
	if err != nil {
		t.Logf("integration: %v: %s", err, output)
	}
	return err
}

func deadPID(t *testing.T) int {
	t.Helper()
	command := exec.Command("/bin/sh", "-c", "exit 0")
	if err := command.Run(); err != nil {
		t.Fatal(err)
	}
	return command.Process.Pid
}

// A SIGKILL, reboot or OOM kill during an install leaves the lock behind.
func TestIntegrationRecoversOnlyAbandonedInstallLocks(t *testing.T) {
	t.Parallel()
	for name, test := range map[string]struct {
		owner     func(t *testing.T) string
		age       time.Duration
		recovered bool
	}{
		"dead owner, old":     {func(t *testing.T) string { return "deadnonce:" + strconv.Itoa(deadPID(t)) }, 10 * time.Minute, true},
		"no owner, old":       {func(*testing.T) string { return "" }, 10 * time.Minute, true},
		"live owner, old":     {func(*testing.T) string { return "livenonce:" + strconv.Itoa(os.Getpid()) }, 10 * time.Minute, false},
		"dead owner, recent":  {func(t *testing.T) string { return "deadnonce:" + strconv.Itoa(deadPID(t)) }, 0, false},
		"no owner, acquiring": {func(*testing.T) string { return "" }, 0, false},
	} {
		t.Run(name, func(t *testing.T) {
			home := integrationHome(t)
			lock := filepath.Join(home, ".ibudo", ".shell-integration-bootstrap.lock")
			if err := os.Mkdir(lock, 0700); err != nil {
				t.Fatal(err)
			}
			if owner := test.owner(t); owner != "" {
				if err := os.WriteFile(filepath.Join(lock, "owner"), []byte(owner+"\n"), 0600); err != nil {
					t.Fatal(err)
				}
			}
			stamp := time.Now().Add(-test.age)
			if err := os.Chtimes(lock, stamp, stamp); err != nil {
				t.Fatal(err)
			}
			err := runIntegration(t, home)
			session := filepath.Join(home, ".ibudo", "shell-integration", "ibudo.session")
			if test.recovered {
				if err != nil {
					t.Fatal("abandoned lock blocked the install")
				}
				if _, err := os.Stat(session); err != nil {
					t.Fatal(err)
				}
				if leftovers, _ := filepath.Glob(filepath.Join(home, ".ibudo", ".shell-integration-bootstrap.*")); len(leftovers) != 0 {
					t.Fatalf("recovery left %v", leftovers)
				}
				return
			}
			if err == nil {
				t.Fatal("install ran beside a lock that may still be in use")
			}
			if _, err := os.Stat(lock); err != nil {
				t.Fatal("live lock removed:", err)
			}
			if _, err := os.Stat(session); err == nil {
				t.Fatal("install wrote through a live lock")
			}
		})
	}
}

// Recoverers serialize on a short-lived mutex, so one cannot move aside a fresh
// lock another recoverer just took. A mutex left by a killed recoverer ages out.
func TestIntegrationRecoveryRespectsTheRecoveryMutex(t *testing.T) {
	t.Parallel()
	for name, test := range map[string]struct {
		age       time.Duration
		recovered bool
	}{
		"held by a live recoverer":   {0, false},
		"left by a killed recoverer": {10 * time.Minute, true},
	} {
		t.Run(name, func(t *testing.T) {
			home := integrationHome(t)
			lock := filepath.Join(home, ".ibudo", ".shell-integration-bootstrap.lock")
			mutex := filepath.Join(home, ".ibudo", ".shell-integration-bootstrap.recover")
			for _, directory := range []string{lock, mutex} {
				if err := os.Mkdir(directory, 0700); err != nil {
					t.Fatal(err)
				}
			}
			if err := os.WriteFile(filepath.Join(lock, "owner"), []byte("deadnonce:"+strconv.Itoa(deadPID(t))+"\n"), 0600); err != nil {
				t.Fatal(err)
			}
			old := time.Now().Add(-10 * time.Minute)
			mutexStamp := time.Now().Add(-test.age)
			if os.Chtimes(lock, old, old) != nil || os.Chtimes(mutex, mutexStamp, mutexStamp) != nil {
				t.Fatal("chtimes")
			}
			err := runIntegration(t, home)
			if !test.recovered {
				if err == nil {
					t.Fatal("recovered while another recoverer held the mutex")
				}
				if _, err := os.Stat(lock); err != nil {
					t.Fatal("lock moved while another recoverer held the mutex:", err)
				}
				return
			}
			if err != nil {
				t.Fatal("a killed recoverer's mutex blocked recovery")
			}
			if leftovers, _ := filepath.Glob(filepath.Join(home, ".ibudo", ".shell-integration-bootstrap.*")); len(leftovers) != 0 {
				t.Fatalf("recovery left %v", leftovers)
			}
		})
	}
}

// An upload killed mid-transfer leaves its candidate in the active version directory.
func TestUploadRemovesAbandonedCandidatesOnly(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	directory := filepath.Join(home, ".ibudo", "bin", "ibudo-remote", "test", "linux-amd64")
	if err := os.MkdirAll(directory, 0700); err != nil {
		t.Fatal(err)
	}
	stale := filepath.Join(directory, "ibudo-upload-"+strings.Repeat("a", 32))
	fresh := filepath.Join(directory, "ibudo-upload-"+strings.Repeat("b", 32))
	for _, path := range []string{stale, fresh} {
		if err := os.WriteFile(path, []byte("partial"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	old := time.Now().Add(-time.Hour)
	if err := os.Chtimes(stale, old, old); err != nil {
		t.Fatal(err)
	}
	command := exec.Command("/bin/sh", "-c", ScriptCommand("upload", "test", "linux-amd64", "ibudo-upload-"+strings.Repeat("c", 32)))
	command.Env = []string{"HOME=" + home, "PATH=/usr/bin:/bin"}
	command.Stdin = strings.NewReader("helper")
	if output, err := command.CombinedOutput(); err != nil {
		t.Fatalf("upload: %v: %s", err, output)
	}
	if _, err := os.Stat(stale); !os.IsNotExist(err) {
		t.Fatal("abandoned candidate kept:", err)
	}
	if _, err := os.Stat(fresh); err != nil {
		t.Fatal("recent candidate removed:", err)
	}
}
