package toolintegration

import (
	"bufio"
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

func fixture() Request {
	return Request{Plugins: []Plugin{
		{Name: "ibudo.nvim", Files: []File{{Path: "lua/ibudo/init.lua", Contents: []byte("return {}")}}},
		{Name: "ibudo-tmux", Files: []File{{Path: "ibudo.tmux", Contents: []byte("#!/bin/sh\n"), Executable: true}}},
	}}
}
func runInstall(t *testing.T, home string, request Request) (string, error) {
	t.Helper()
	data, err := json.Marshal(request)
	if err != nil {
		t.Fatal(err)
	}
	return Install(bytes.NewReader(data), home)
}
func requireInstall(t *testing.T, home string, request Request, want string) {
	t.Helper()
	got, err := runInstall(t, home, request)
	if err != nil || got != want {
		t.Fatalf("got %q, %v; want %q", got, err, want)
	}
}
func TestInstallReuseUpdate(t *testing.T) {
	home := t.TempDir()
	request := fixture()
	requireInstall(t, home, request, "installed")
	base := filepath.Join(home, ".ibudo", "integrations")
	script := filepath.Join(base, "ibudo-tmux", "ibudo.tmux")
	before, _ := os.Stat(script)
	if before.Mode().Perm()&0100 == 0 {
		t.Fatal("script not executable")
	}
	requireInstall(t, home, request, "unchanged")
	after, _ := os.Stat(script)
	if !os.SameFile(before, after) || !before.ModTime().Equal(after.ModTime()) {
		t.Fatal("reused file replaced")
	}
	// Existing local installations use ordinary readable modes.
	if err := os.Chmod(filepath.Dir(script), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(script, 0755); err != nil {
		t.Fatal(err)
	}
	requireInstall(t, home, request, "unchanged")
	stale := filepath.Join(base, "ibudo-tmux", "stale")
	if err := os.WriteFile(stale, []byte("old"), 0644); err != nil {
		t.Fatal(err)
	}
	unrelated := filepath.Join(base, "dev")
	if err := os.Mkdir(unrelated, 0755); err != nil {
		t.Fatal(err)
	}
	request.Plugins[1].Files[0].Executable = false
	request.Plugins[0].Files[0].Contents = []byte("return {updated=true}")
	requireInstall(t, home, request, "installed")
	if _, err := os.Stat(stale); !os.IsNotExist(err) {
		t.Fatal("stale file remains")
	}
	after, _ = os.Stat(script)
	if after.Mode().Perm()&0111 != 0 {
		t.Fatal("executable mode retained")
	}
	if _, err := os.Stat(unrelated); err != nil {
		t.Fatal("unrelated path removed")
	}
	requireInstall(t, home, request, "unchanged")
}
func TestInvalidRequestsDoNotMutate(t *testing.T) {
	for _, name := range []string{"../escape", "/absolute", "a/../b", ".", "a//b", "a\\b", "a\x00b"} {
		t.Run(name, func(t *testing.T) {
			home := t.TempDir()
			request := fixture()
			request.Plugins[1].Files[0].Path = name
			if _, err := runInstall(t, home, request); err == nil {
				t.Fatal("accepted invalid path")
			}
			if _, err := os.Stat(filepath.Join(home, ".ibudo")); !os.IsNotExist(err) {
				t.Fatal("mutated before validation")
			}
		})
	}
	for _, modify := range []func(*Request){
		func(r *Request) { r.Plugins[1].Name = r.Plugins[0].Name },
		func(r *Request) { r.Plugins[1].Files = nil },
		func(r *Request) { r.Plugins[0].Files = append(r.Plugins[0].Files, r.Plugins[0].Files[0]) },
		func(r *Request) { r.Plugins[0].Files = append(r.Plugins[0].Files, File{Path: "lua"}) },
		func(r *Request) { r.Plugins[0].Files[0].Contents = make([]byte, maxContents+1) },
		func(r *Request) {
			for i := 0; i < maxFiles; i++ {
				r.Plugins[0].Files = append(r.Plugins[0].Files, File{Path: "extra" + strconv.Itoa(i)})
			}
		},
	} {
		r := fixture()
		modify(&r)
		if _, err := runInstall(t, t.TempDir(), r); err == nil {
			t.Fatal("accepted invalid request")
		}
	}
	for _, input := range []string{`{`, `{"plugins":[],"unknown":true}`, strings.Repeat(" ", maxInput+1)} {
		if _, err := Install(strings.NewReader(input), t.TempDir()); err == nil {
			t.Fatal("accepted malformed input")
		}
	}
}
func TestRejectUnsafeDestinations(t *testing.T) {
	for _, relative := range []string{".ibudo", ".ibudo/integrations", ".ibudo/integrations/ibudo.nvim", ".ibudo/integrations/ibudo.nvim/lua/ibudo/init.lua", ".ibudo/integrations/.ibudo.nvim.backup", ".ibudo/integrations/.ibudo.nvim.stage", ".ibudo/integrations/.install.lock"} {
		t.Run(relative, func(t *testing.T) {
			home := t.TempDir()
			outside := t.TempDir()
			requireInstall(t, home, fixture(), "installed")
			target := filepath.Join(home, relative)
			if err := os.RemoveAll(target); err != nil {
				t.Fatal(err)
			}
			if err := os.Symlink(outside, target); err != nil {
				t.Fatal(err)
			}
			if _, err := runInstall(t, home, fixture()); err == nil {
				t.Fatal("accepted symlink")
			}
			if _, err := os.Stat(outside); err != nil {
				t.Fatal("outside removed")
			}
		})
	}
	for _, kind := range []string{"writable", "fifo", "hardlink"} {
		t.Run(kind, func(t *testing.T) {
			home := t.TempDir()
			requireInstall(t, home, fixture(), "installed")
			target := filepath.Join(home, ".ibudo/integrations/ibudo-tmux/ibudo.tmux")
			switch kind {
			case "writable":
				if err := os.Chmod(target, 0777); err != nil {
					t.Fatal(err)
				}
			case "fifo":
				os.Remove(target)
				if err := syscall.Mkfifo(target, 0600); err != nil {
					t.Fatal(err)
				}
			case "hardlink":
				if err := os.Link(target, filepath.Join(home, "other")); err != nil {
					t.Fatal(err)
				}
			}
			if _, err := runInstall(t, home, fixture()); err == nil {
				t.Fatal("accepted unsafe destination")
			}
		})
	}
}
func TestConcurrentInstall(t *testing.T) {
	home := t.TempDir()
	var group sync.WaitGroup
	results := make(chan string, 8)
	for i := 0; i < 8; i++ {
		group.Add(1)
		go func() {
			defer group.Done()
			data, _ := json.Marshal(fixture())
			result, err := Install(bytes.NewReader(data), home)
			if err != nil {
				results <- "error"
			} else {
				results <- result
			}
		}()
	}
	group.Wait()
	close(results)
	installed := 0
	for result := range results {
		if result == "installed" {
			installed++
		} else if result != "unchanged" {
			t.Fatal(result)
		}
	}
	if installed != 1 {
		t.Fatalf("installed %d times", installed)
	}
}
func TestLockTimeoutAndRelease(t *testing.T) {
	name := filepath.Join(t.TempDir(), "lock")
	first, err := acquireLock(name, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	if second, err := acquireLock(name, 30*time.Millisecond); err == nil {
		second.Close()
		t.Fatal("lock not bounded")
	}
	first.Close()
	second, err := acquireLock(name, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	second.Close()
}
func TestInterruptedSwapRecovery(t *testing.T) {
	for _, phase := range []string{"stage", "backup", "published"} {
		t.Run(phase, func(t *testing.T) {
			home := t.TempDir()
			request := fixture()
			requireInstall(t, home, request, "installed")
			base := filepath.Join(home, ".ibudo/integrations")
			destination := treePath(base, "ibudo.nvim", "")
			backup := treePath(base, "ibudo.nvim", ".backup")
			stage := treePath(base, "ibudo.nvim", ".stage")
			if err := writeTree(stage, []File{{Path: "incomplete", Contents: []byte("partial")}}); err != nil {
				t.Fatal(err)
			}
			if phase != "stage" {
				if err := os.Rename(destination, backup); err != nil {
					t.Fatal(err)
				}
			}
			if phase == "published" {
				if err := writeTree(destination, request.Plugins[0].Files); err != nil {
					t.Fatal(err)
				}
			}
			requireInstall(t, home, request, "unchanged")
			for _, name := range []string{stage, backup} {
				if _, err := os.Stat(name); !os.IsNotExist(err) {
					t.Fatal("recovery debris remains")
				}
			}
		})
	}
}

func TestLockReleasedAfterProcessDeath(t *testing.T) {
	if name := os.Getenv("IBUDO_TEST_INSTALL_LOCK"); name != "" {
		lock, err := acquireLock(name, time.Second)
		if err != nil {
			os.Exit(2)
		}
		defer lock.Close()
		os.Stdout.WriteString("locked\n")
		time.Sleep(time.Minute)
		return
	}
	name := filepath.Join(t.TempDir(), "lock")
	command := exec.Command(os.Args[0], "-test.run=^TestLockReleasedAfterProcessDeath$")
	command.Env = append(os.Environ(), "IBUDO_TEST_INSTALL_LOCK="+name)
	output, err := command.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := command.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { command.Process.Kill(); command.Wait() }()
	if line, err := bufio.NewReader(output).ReadString('\n'); err != nil || line != "locked\n" {
		t.Fatalf("child lock: %q %v", line, err)
	}
	if lock, err := acquireLock(name, 30*time.Millisecond); err == nil {
		lock.Close()
		t.Fatal("child did not hold lock")
	}
	if err := command.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	command.Wait()
	lock, err := acquireLock(name, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	lock.Close()
}
