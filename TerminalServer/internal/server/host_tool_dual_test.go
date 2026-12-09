package server

import (
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"ibudo-remote/hosttools"

	"ibudo-terminal-server/internal/sshprofile"
)

type appToolRequest struct {
	Address struct {
		AppBootID string `json:"app_boot_id"`
		Pane      string `json:"pane"`
	}
	Intent struct {
		Kind     string
		ActionID string `json:"action_id"`
		Payload  struct {
			CurrentFile string `json:"current_file"`
		}
	}
}

func recordingToolApp(t *testing.T) (string, <-chan appToolRequest, func()) {
	t.Helper()
	socket, err := os.CreateTemp("/tmp", "ibudo-tool-app-")
	if err != nil {
		t.Fatal(err)
	}
	path := socket.Name()
	socket.Close()
	os.Remove(path)
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	requests := make(chan appToolRequest, 64)
	go func() {
		for {
			conn, err := listener.AcceptUnix()
			if err != nil {
				return
			}
			func() {
				defer conn.Close()
				conn.SetDeadline(time.Now().Add(time.Second))
				var request appToolRequest
				if json.NewDecoder(conn).Decode(&request) != nil {
					return
				}
				requests <- request
				_ = json.NewEncoder(conn).Encode(map[string]any{"ok": true, "data": map[string]int{"context_generation": 1}})
			}()
		}
	}()
	return path, requests, func() { listener.Close() }
}

func existingToolTmux(t *testing.T, home, tmux string) (string, func(...string) string) {
	t.Helper()
	socket, err := os.CreateTemp("/tmp", "ibudo-dual-tmux-")
	if err != nil {
		t.Fatal(err)
	}
	path := socket.Name()
	socket.Close()
	os.Remove(path)
	run := func(args ...string) string {
		t.Helper()
		command := exec.Command(tmux, append([]string{"-S", path}, args...)...)
		command.Env = append(os.Environ(), "HOME="+home, "SHELL=/bin/sh", "IBUDO_SOCKET_PATH=/tmp/stale-app.sock")
		output, err := command.CombinedOutput()
		if err != nil {
			t.Fatalf("tmux %v: %v: %s", args, err, output)
		}
		return strings.TrimSpace(string(output))
	}
	t.Cleanup(func() {
		_ = exec.Command(tmux, "-S", path, "kill-server").Run()
		_ = os.Remove(path) // tmux leaves the socket file behind
	})
	run("-f", "/dev/null", "new-session", "-d", "-s", "old", "/bin/sh")
	return path, run
}

func TestOwnerAppNeovimPublishesBothRoutes(t *testing.T) {
	t.Parallel()
	nvim, err := exec.LookPath("nvim")
	if err != nil {
		t.Skip("nvim is required")
	}
	for _, name := range []string{"direct", "preexisting-tmux", "app-unavailable", "helper-unavailable", "legacy-direct"} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			testOwnerAppNeovimRoutes(t, nvim, name)
		})
	}
}

func testOwnerAppNeovimRoutes(t *testing.T, nvim, scenario string) {
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	appSocket, appRequests, closeApp := recordingToolApp(t)
	s := testServer(t)
	s.id = "owner-server-epoch"
	s.hostHome = home
	s.resourcesRoot = bundledHostToolFixture(t)
	plugin := filepath.Join(s.resourcesRoot, "tool-integrations", "ibudo.nvim")
	initial := filepath.Join(home, "first.txt")
	update := filepath.Join(home, "second.txt")
	setup := "lua require('ibudo').setup()"
	if scenario == "legacy-direct" {
		// Older plugins only selected helper mode from the original helper key.
		setup = "lua assert(vim.env.IBUDO_REMOTE_TOOL_HELPER == nil); vim.env.IBUDO_REMOTE_TOOL_DUAL_HELPER = nil; require('ibudo').setup()"
	}
	args := []string{nvim, "-u", "NONE", "-i", "NONE", "--cmd", "set runtimepath^=" + plugin, "-c", setup, "--", initial}
	insideTmux := scenario == "preexisting-tmux"
	var tmuxSocket, tmux string
	var tmuxRun func(...string) string
	var nvimArgs []string
	if insideTmux {
		tmux, err = exec.LookPath("tmux")
		if err != nil {
			t.Skip("tmux is required")
		}
		tmuxSocket, tmuxRun = existingToolTmux(t, home, tmux)
		nvimArgs = args
		args = []string{tmux, "-S", tmuxSocket, "attach-session", "-t", "old"}
	}
	if scenario == "app-unavailable" {
		closeApp()
	}
	if scenario == "helper-unavailable" {
		args = append([]string{"/usr/bin/env", "IBUDO_REMOTE_TOOL_DUAL_HELPER=/missing-helper"}, args...)
	}
	c := connectTest(t, s)
	c.send(t, request{
		Op: "attach", Backend: "ghostty", TerminalID: "owner-dual",
		Command: &launchCommand{Kind: "direct", Arguments: args},
		Environment: map[string]string{
			"HOME": home, "PATH": os.Getenv("PATH"), "TERM": "xterm-256color",
			"IBUDO_SOCKET_PATH": appSocket, "IBUDO_APP_BOOT_ID": "old-app-epoch",
			"IBUDO_WORKSPACE_ID": "workspace", "IBUDO_WORKSPACE_TAB_ID": "tab", "IBUDO_PANE_ID": "pane",
			"IBUDO_REMOTE_TOOL_HELPER": "/injected-helper", "IBUDO_REMOTE_TOOL_CHANNEL": "forged-channel",
		},
	})
	c.kind(t, "snapshot")
	_ = c.conn.SetReadDeadline(time.Time{})
	drained := make(chan struct{})
	go func() {
		defer close(drained)
		for {
			var e event
			if c.decoder.Decode(&e) != nil {
				return
			}
		}
	}()
	t.Cleanup(func() {
		c.conn.Close()
		<-drained
	})
	if insideTmux {
		deadline := time.Now().Add(3 * time.Second)
		for tmuxRun("list-clients") == "" && time.Now().Before(deadline) {
			time.Sleep(20 * time.Millisecond)
		}
		// Load the updated integration after attaching a new outer PTY to the old tmux server.
		seed := tmuxRun("display-message", "-p", "-t", "old", "#{socket_path},#{pid},0")
		pane := tmuxRun("display-message", "-p", "-t", "old", "#{pane_id}")
		plugin := filepath.Join(home, ".ibudo", "integrations", "ibudo-tmux", "ibudo.tmux")
		install := exec.Command(plugin)
		install.Env = append(os.Environ(), "HOME="+home, "TMUX="+seed, "TMUX_PANE="+pane)
		if output, err := install.CombinedOutput(); err != nil {
			t.Fatalf("load tmux plugin: %v: %s", err, output)
		}
		if tmuxRun("show-options", "-gqv", "@ibudo-tmux-diagnostic") != "supported" {
			t.Fatalf("tmux plugin did not load: %s", tmuxRun("show-options", "-gqv", "@ibudo-tmux-diagnostic"))
		}
		tmuxRun("set-option", "-sg", "escape-time", "0")
		if _, err := os.Stat(filepath.Join(home, ".ibudo", "tool-routes")); !os.IsNotExist(err) {
			t.Fatalf("dual route leaked into the legacy discovery directory: %v", err)
		}
		probe := exec.Command(filepath.Join(home, ".ibudo", "tool-helper"), "internal-tool-route")
		probe.Env = append(os.Environ(), "HOME="+home, "TMUX="+seed, "TMUX_PANE="+pane)
		if err, ok := probe.Run().(*exec.ExitError); !ok || err.ExitCode() != 4 {
			t.Fatalf("legacy plugin probe should choose local mode: %v", err)
		}
		for i, arg := range nvimArgs {
			nvimArgs[i] = sshprofile.ShellQuote(arg)
		}
		tmuxRun("send-keys", "-t", "old", "-l", strings.Join(nvimArgs, " "))
		tmuxRun("send-keys", "-t", "old", "Enter")
	}
	waitApp := func(kind, action, file string) {
		t.Helper()
		timeout := time.After(15 * time.Second)
		for {
			select {
			case r := <-appRequests:
				if r.Intent.Kind != kind || r.Intent.ActionID != action || (file != "" && r.Intent.Payload.CurrentFile != file) {
					continue
				}
				if r.Address.AppBootID != s.id || r.Address.Pane != "pane:pane" {
					t.Fatalf("wrong local app address: %+v", r.Address)
				}
				return
			case <-timeout:
				t.Fatalf("app did not receive %s %s %s", kind, action, file)
			}
		}
	}
	s.mu.Lock()
	terminal := s.terminals["owner-dual"]
	s.mu.Unlock()
	if terminal.tools == nil {
		t.Fatal("explicit owner command has no server tool bridge")
	}
	waitTool := func(file string) {
		t.Helper()
		deadline := time.Now().Add(15 * time.Second)
		for time.Now().Before(deadline) {
			if slices.ContainsFunc(terminal.tools.Snapshot().Registrations, func(reg hosttools.Registration) bool {
				return reg.Address.ToolKind == "nvim" && reg.CurrentFile != nil && *reg.CurrentFile == file
			}) {
				return
			}
			time.Sleep(20 * time.Millisecond)
		}
		t.Fatalf("server did not receive %s", file)
	}
	appAvailable := scenario != "app-unavailable"
	helperAvailable := scenario != "helper-unavailable" && scenario != "legacy-direct"
	if appAvailable {
		waitApp("tool_context.nvim.register", "", initial)
	}
	if helperAvailable {
		waitTool(initial)
	}
	if insideTmux {
		deadline := time.Now().Add(8 * time.Second)
		for !slices.ContainsFunc(terminal.tools.Snapshot().Registrations, func(reg hosttools.Registration) bool {
			return reg.Address.ToolKind == "tmux" && reg.IsCurrent
		}) {
			if time.Now().After(deadline) {
				t.Fatal("tmux monitor did not register alongside the editor")
			}
			time.Sleep(20 * time.Millisecond)
		}
	}
	c.send(t, request{Op: "input", Data: []byte("\x1b")})
	time.Sleep(60 * time.Millisecond)
	c.send(t, request{Op: "input", Data: []byte(":edit " + update + "\r")})
	if appAvailable {
		waitApp("tool_context.nvim.update", "", update)
	}
	if helperAvailable {
		waitTool(update)
	}
	if appAvailable {
		c.send(t, request{Op: "input", Data: []byte("\x1b:IbudoOpenCurrent\r")})
		waitApp("action.run", "tool.nvim.open_file_in_ibudo", "")
		comment := fmt.Sprintf("lua vim.ui.input = function(_, reply) reply(%s) end; vim.cmd.IbudoComment()", strconv.Quote("comment fixture"))
		c.send(t, request{Op: "input", Data: []byte("\x1b:" + comment + "\r")})
		waitApp("action.run", "tool.nvim.add_comment", "")
	}
	if !helperAvailable && len(terminal.tools.Snapshot().Registrations) != 0 {
		t.Fatal("editor unexpectedly used the helper route")
	}
	c.send(t, request{Op: "input", Data: []byte("\x1b:IbudoUnregister\r")})
	if appAvailable {
		waitApp("tool_context.nvim.unregister", "", "")
	}
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if !slices.ContainsFunc(terminal.tools.Snapshot().Registrations, func(reg hosttools.Registration) bool {
			return reg.Address.ToolKind == "nvim"
		}) {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("server registration survived plugin unload")
}

func TestOwnerAppReattachDoesNotAddToolRoute(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	s := testServer(t)
	s.id = "owner-server-epoch"
	s.hostHome = home
	s.resourcesRoot = home
	r := request{
		Op: "attach", Backend: "ghostty", TerminalID: "pre-upgrade-owner",
		Command:     &launchCommand{Kind: "direct", Arguments: []string{"/bin/sh", "-c", "read answer"}},
		Environment: map[string]string{"HOME": home, "IBUDO_SOCKET_PATH": "/tmp/fixture-app.sock"},
	}
	c := connectTest(t, s)
	c.send(t, r)
	first := c.kind(t, "snapshot")
	c.conn.Close()
	s.resourcesRoot = bundledHostToolFixture(t)
	next := connectTest(t, s)
	next.send(t, r)
	if second := next.kind(t, "snapshot"); first.PID != second.PID {
		t.Fatalf("reattach replaced the PTY: %d -> %d", first.PID, second.PID)
	}
	s.mu.Lock()
	tools := s.terminals[r.TerminalID].tools
	s.mu.Unlock()
	if tools != nil {
		t.Fatal("reattach added routing to a running PTY")
	}
	fresh := connectTest(t, s)
	r.TerminalID = "post-upgrade-owner"
	fresh.send(t, r)
	fresh.kind(t, "snapshot")
	s.mu.Lock()
	tools = s.terminals[r.TerminalID].tools
	s.mu.Unlock()
	if tools == nil {
		t.Fatal("new PTY did not receive a route")
	}
}
