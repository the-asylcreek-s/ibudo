package server

import (
	"fmt"
	"io/fs"
	"os/exec"
	"slices"
	"time"

	"ibudo-remote/hosttools"
	"os"
	"path/filepath"
	"testing"

	"ibudo-terminal-server/internal/sshprofile"
)

func bundledHostToolFixture(t *testing.T) string {
	t.Helper()
	path, err := filepath.Abs("../../../.build/terminal-server/IbudoTerminalServer.app/Contents/Resources")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(path, "host-tool-helper")); err != nil {
		t.Fatalf("build the terminal server fixture with just terminal-server-build: %v", err)
	}
	return path
}

func TestHostDefaultsInstallsToolIntegrations(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	source := bundledHostToolFixture(t)
	attach := func(resources string) *wireClient {
		s := testServer(t)
		s.id = "test-owner-epoch"
		s.hostHome = home
		s.hostEnv = map[string]string{"SHELL": "/bin/sh", "ENV": ""}
		s.resourcesRoot = resources
		c := connectTest(t, s)
		c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "owner-tools", HostDefaults: true})
		c.kind(t, "snapshot")
		return c
	}

	// An unavailable bundle leaves input working.
	c := attach(filepath.Join(home, "missing-resources"))
	c.send(t, request{Op: "input", Data: []byte("printf 'SHELL:%s\\n' usable\r")})
	c.output(t, "SHELL:usable")

	attach(source)
	before := make(map[string]fs.FileInfo)
	for _, plugin := range []string{"ibudo.nvim/plugin/ibudo.lua"} {
		path := filepath.Join(home, ".ibudo", "integrations", plugin)
		info, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		before[path] = info
	}
	attach(source)
	for path, info := range before {
		current, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		if !os.SameFile(info, current) || !info.ModTime().Equal(current.ModTime()) {
			t.Errorf("unchanged plugin replaced on the second server run: %s", path)
		}
	}
}

func TestHostDefaultsNeovimRoutes(t *testing.T) {
	t.Parallel()
	nvim, err := exec.LookPath("nvim")
	if err != nil {
		t.Skip("nvim is required")
	}
	tmux, err := exec.LookPath("tmux")
	if err != nil {
		t.Skip("tmux is required")
	}
	for _, insideTmux := range []bool{false, true} {
		for _, debug := range []bool{false, true} {
			t.Run(fmt.Sprintf("tmux=%t/debug=%t", insideTmux, debug), func(t *testing.T) {
				t.Parallel()
				s := testServer(t)
				s.id, s.debugTools = "test-owner-epoch", debug
				s.resourcesRoot = bundledHostToolFixture(t)
				home, err := filepath.EvalSymlinks(t.TempDir())
				if err != nil {
					t.Fatal(err)
				}
				s.hostHome = home
				s.hostEnv = map[string]string{"SHELL": "/bin/sh", "ENV": ""}
				// Discovery runs only on a server with its host services.
				h, err := newHostServices(s.dir, s.id)
				if err != nil {
					t.Fatal(err)
				}
				s.host, h.owner = h, s
				base := filepath.Join(home, ".ibudo")
				route := base
				if debug {
					route = filepath.Join(route, "dev")
					seedProductionToolFiles(t, base)
				}
				c := connectTest(t, s)
				const id = "owner-nvim"
				r := request{Op: "attach", Backend: "ghostty", TerminalID: id, HostDefaults: true}
				c.send(t, r)
				first := c.kind(t, "snapshot")

				file := filepath.Join(home, "owner.txt")
				command := sshprofile.ShellQuote(nvim) + " -u NONE -i NONE -- " + sshprofile.ShellQuote(file)
				if insideTmux {
					socketFile, err := os.CreateTemp("/tmp", "ibudo-host-tmux-test-")
					if err != nil {
						t.Fatal(err)
					}
					socketFile.Close()
					socket := socketFile.Name()
					os.Remove(socket)
					t.Cleanup(func() {
						_ = exec.Command(tmux, "-S", socket, "kill-server").Run()
						_ = os.Remove(socket) // tmux leaves the socket file behind
					})
					command = sshprofile.ShellQuote(tmux) + " -S " + sshprofile.ShellQuote(socket) + " -f /dev/null new-session " + sshprofile.ShellQuote(command)
				}
				c.send(t, request{Op: "input", Data: []byte("exec " + command + "\r")})

				s.mu.Lock()
				terminal := s.terminals[id]
				s.mu.Unlock()
				if terminal.tools == nil {
					t.Fatal("missing tool service")
				}
				deadline := time.Now().Add(10 * time.Second)
				var snapshot hosttools.Snapshot
				tools := 1 // the editor; a tmux client in front is discovered as well
				if insideTmux {
					tools++
				}
				registered := false
				for time.Now().Before(deadline) {
					snapshot = terminal.tools.Snapshot()
					registered = slices.ContainsFunc(snapshot.Registrations, func(reg hosttools.Registration) bool {
						return reg.Address.ToolKind == "nvim" && reg.CurrentFile != nil && *reg.CurrentFile == file &&
							(reg.TmuxPaneID != "") == insideTmux
					})
					if registered {
						break
					}
					time.Sleep(20 * time.Millisecond)
				}
				if !registered || snapshot.Address.PaneContentID != id || len(snapshot.Registrations) != tools {
					t.Fatalf("wrong terminal context: %+v", snapshot)
				}
				pointer := filepath.Join(route, "tool-helper")
				if _, err := os.Readlink(pointer); err != nil {
					t.Fatal(err)
				}
				paths, err := os.ReadDir(filepath.Join(route, "tool-routes"))
				if err != nil || len(paths) != 1 {
					t.Fatalf("expected one published TTY route, got %v (%v)", paths, err)
				}

				c.conn.Close()
				next := connectTest(t, s)
				next.send(t, r)
				if after := next.kind(t, "snapshot"); after.PID != first.PID || terminal.tools.Snapshot().Revision < snapshot.Revision {
					t.Fatal("reattachment changed the running PTY or tool context")
				}
				if insideTmux {
					closer := connectTest(t, s)
					closer.send(t, request{Op: "terminate", TerminalID: id})
					closer.kind(t, "terminated")
				} else {
					next.send(t, request{Op: "input", Data: []byte("\x1b:qa!\r")})
					next.kind(t, "exited")
				}
				if entries, err := os.ReadDir(filepath.Join(route, "tool-routes")); err != nil || len(entries) != 0 {
					t.Fatalf("TTY route survived terminal close: %v (%v)", entries, err)
				}
				if debug {
					checkProductionToolFiles(t, base)
				}
			})
		}
	}
}

func seedProductionToolFiles(t *testing.T, base string) {
	t.Helper()
	for _, path := range []string{"tool-helper", "integrations/production", "tool-routes/production", "remote-cwd-v1/production"} {
		name := filepath.Join(base, path)
		if err := os.MkdirAll(filepath.Dir(name), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(name, []byte(path), 0600); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(name, time.Unix(42, 0), time.Unix(42, 0)); err != nil {
			t.Fatal(err)
		}
	}
}

func checkProductionToolFiles(t *testing.T, base string) {
	t.Helper()
	var actual []string
	err := filepath.WalkDir(base, func(path string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(base, path)
		if err != nil {
			return err
		}
		if rel == "dev" || rel == "integrations/dev" {
			return filepath.SkipDir
		}
		if entry.IsDir() {
			return nil
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if string(data) != rel || info.ModTime().Unix() != 42 {
			t.Errorf("unexpected production write at %s", rel)
		}
		actual = append(actual, rel)
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"integrations/production", "remote-cwd-v1/production", "tool-helper", "tool-routes/production"}; !slices.Equal(actual, want) {
		t.Fatalf("production tree changed: %v", actual)
	}
}
