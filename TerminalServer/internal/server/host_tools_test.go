package server

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"ibudo-remote/hosttools"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

func TestHostToolEnvelopeAndUnavailableTerminal(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	s.id = "tools-epoch"
	h, err := newHostServices(s.dir, s.id)
	if err != nil {
		t.Fatal(err)
	}
	s.host, h.owner = h, s
	info := hostExchange(t, s, hostapi.Request{Version: 1, ID: "info", Method: "server.info"})
	var advertised struct {
		Methods []string
	}
	if info.Error != nil || json.Unmarshal(info.Result, &advertised) != nil {
		t.Fatalf("host info: %+v", info)
	}
	for _, method := range []string{"tools.read", "tools.action"} {
		if !slices.Contains(advertised.Methods, method) {
			t.Errorf("missing %s", method)
		}
	}
	read := hostExchange(t, s, hostapi.Request{Version: 1, ID: "read", Identity: &h.identity, Method: "tools.read",
		Payload: json.RawMessage(`{"terminalID":"missing"}`)})
	if read.Error != nil || string(read.Result) != `{"terminalID":"missing","state":"unavailable","toolsRevision":0}` {
		t.Fatalf("missing terminal did not produce an unavailable result: %+v %s", read, read.Result)
	}
}

func existingToolTmux(t *testing.T, home, tmux string) (string, func(...string) string) {
	t.Helper()
	socket, err := os.CreateTemp("/tmp", "ibudo-host-tmux-")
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

func hostToolFixture(t *testing.T) (*server, string) {
	t.Helper()
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	s := testServer(t)
	s.id = "tool-fixture-epoch"
	s.hostHome = home
	s.hostEnv = map[string]string{"ZDOTDIR": home, "SHELL": "/bin/zsh", "ENV": ""}
	s.resourcesRoot = bundledHostToolFixture(t)
	h, err := newHostServices(s.dir, s.id)
	if err != nil {
		t.Fatal(err)
	}
	s.host, h.owner = h, s
	t.Cleanup(func() {
		s.mu.Lock()
		defer s.mu.Unlock()
		for terminal := range s.children {
			if terminal.tools != nil {
				terminal.tools.Close()
			}
		}
	})
	return s, home
}

func toolRequest(t *testing.T, s *server, method string, payload any) hostapi.Response {
	t.Helper()
	raw, err := json.Marshal(payload)
	if err != nil {
		t.Fatal(err)
	}
	return hostExchange(t, s, hostapi.Request{Version: 1, ID: "tools", Identity: &s.host.identity, Method: method, Payload: raw})
}

func readToolState(t *testing.T, s *server, terminalID string) hostToolObservation {
	t.Helper()
	result := toolRequest(t, s, "tools.read", map[string]string{"terminalID": terminalID})
	var observation hostToolObservation
	if result.Error != nil || json.Unmarshal(result.Result, &observation) != nil || observation.TerminalID != terminalID {
		t.Fatalf("tools.read: %+v %s", result.Error, result.Result)
	}
	return observation
}

func toolRegistration(t *testing.T, s *server, terminalID, kind string) (hostToolObservation, hosttools.Registration) {
	t.Helper()
	for deadline := time.Now().Add(10 * time.Second); time.Now().Before(deadline); {
		observation := readToolState(t, s, terminalID)
		if observation.Snapshot != nil {
			for _, registration := range observation.Snapshot.Registrations {
				if registration.Address.ToolKind == kind && registration.IsCurrent {
					return observation, registration
				}
			}
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatalf("no current %s for %s", kind, terminalID)
	return hostToolObservation{}, hosttools.Registration{}
}

func toolActionRequest(t *testing.T, s *server, state hostToolObservation, action hosttools.Request) hostapi.Response {
	t.Helper()
	return toolRequest(t, s, "tools.action", map[string]any{
		"terminalID": state.TerminalID, "incarnation": state.Incarnation, "action": action,
	})
}

func toolAction(method string, register hosttools.Registration) hosttools.Request {
	return hosttools.Request{Method: method, Address: register.Address, RegistrationID: register.RegistrationID,
		RegistrationGeneration: register.RegistrationGeneration, CapabilityID: register.CapabilityID}
}

func drainToolTerminal(t *testing.T, c *wireClient) {
	t.Helper()
	c.conn.SetReadDeadline(time.Time{})
	done := make(chan struct{})
	go func() {
		defer close(done)
		for {
			var e event
			if c.decoder.Decode(&e) != nil {
				return
			}
		}
	}()
	t.Cleanup(func() {
		c.conn.Close()
		<-done
	})
}

func TestHostToolsReadAndOpenNeovim(t *testing.T) {
	t.Parallel()
	nvim, err := exec.LookPath("nvim")
	if err != nil {
		t.Skip("nvim is required")
	}
	s, home := hostToolFixture(t)
	root := filepath.Join(home, "workspace")
	if err := os.Mkdir(root, 0700); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{filepath.Join(home, "outside.txt"), filepath.Join(root, "initial.txt"),
		filepath.Join(root, "vertical.txt"), filepath.Join(root, "horizontal.txt")} {
		if err := os.WriteFile(path, []byte("fixture\n"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	const id = "host-editor"
	// Discovery attaches to an unconfigured Neovim: no plugin is loaded.
	args := []string{nvim, "-u", "NONE", "-i", "NONE", "--", filepath.Join(root, "initial.txt")}
	client := connectTest(t, s)
	client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, CWD: root, HostDefaults: true})
	client.kind(t, "snapshot")
	drainToolTerminal(t, client)
	for i, arg := range args {
		args[i] = sshprofile.ShellQuote(arg)
	}
	client.send(t, request{Op: "input", Data: []byte(strings.Join(args, " ") + "\r")})
	observation, register := toolRegistration(t, s, id, "nvim")
	repeated := readToolState(t, s, id)
	if observation.State != "available" || observation.Incarnation == "" ||
		repeated.Incarnation != observation.Incarnation || repeated.Snapshot == nil || repeated.Snapshot.Revision < observation.Snapshot.Revision {
		t.Fatalf("read did not preserve incarnation or revision: %+v, %+v", observation, repeated)
	}
	action := toolAction("tool.nvim.open", register)
	action.OpenMode = "current_window"
	action.AbsoluteRemotePath = filepath.Join(root, "initial.txt")
	stale := observation
	stale.Incarnation = "previous"
	if got := toolActionRequest(t, s, stale, action); got.Error == nil || got.Error.Code != "stale_tool_identity" {
		t.Fatalf("stale incarnation accepted: %+v", got)
	}
	for _, invalid := range []string{"outside.txt", root + "/../outside.txt", filepath.Join(home, "line\nbreak.txt")} {
		action.AbsoluteRemotePath = invalid
		if got := toolActionRequest(t, s, observation, action); got.Error == nil || got.Error.Code != "invalid_tool_target" {
			t.Fatalf("invalid target %q: %+v", invalid, got.Error)
		}
	}
	stateFile := filepath.Join(home, "editor-state")
	assertEditor := func(windows int, path string) {
		t.Helper()
		stateCommand := fmt.Sprintf("lua vim.fn.writefile({tostring(#vim.api.nvim_list_wins()), vim.api.nvim_buf_get_name(0)}, %q)", stateFile)
		client.send(t, request{Op: "input", Data: []byte("\x1b:" + stateCommand + "\r")})
		want := fmt.Sprintf("%d\n%s\n", windows, path)
		for deadline := time.Now().Add(3 * time.Second); time.Now().Before(deadline); {
			data, _ := os.ReadFile(stateFile)
			if string(data) == want {
				return
			}
			time.Sleep(20 * time.Millisecond)
		}
		got, _ := os.ReadFile(stateFile)
		t.Fatalf("editor state = %q, want %q", got, want)
	}
	assertEditor(1, filepath.Join(root, "initial.txt"))
	for i, item := range []struct{ mode, file string }{
		{"current_window", filepath.Join(home, "outside.txt")},
		{"vertical_split", filepath.Join(root, "vertical.txt")},
		{"horizontal_split", filepath.Join(root, "horizontal.txt")},
	} {
		action.OpenMode, action.AbsoluteRemotePath = item.mode, item.file
		if result := toolActionRequest(t, s, observation, action); result.Error != nil {
			t.Fatalf("%s: %+v", item.mode, result.Error)
		}
		assertEditor(i+1, action.AbsoluteRemotePath)
	}
	// The editor leaves the foreground while its previous registration is still fresh.
	client.send(t, request{Op: "input", Data: []byte("\x1b:suspend\r")})
	for deadline := time.Now().Add(3 * time.Second); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
		s.mu.Lock()
		terminal := s.terminals[id]
		s.mu.Unlock()
		terminal.mu.Lock()
		foreground := terminal.foregroundGroup()
		pid := terminal.pid
		terminal.mu.Unlock()
		if foreground == pid {
			result := toolActionRequest(t, s, observation, action)
			if result.Error == nil || result.Error.Code != "stale_tool_identity" {
				t.Fatalf("suspended editor accepted action: %+v (%+v)", result, result.Error)
			}
			return
		}
	}
	t.Fatal("Neovim did not leave the foreground")
}

func TestHostToolsSelectOnlyOwningTmuxClient(t *testing.T) {
	t.Parallel()
	tmux, err := exec.LookPath("tmux")
	if err != nil {
		t.Skip("tmux is required")
	}
	s, home := hostToolFixture(t)
	attach := func(id string) (func(...string) string, string) {
		t.Helper()
		socket, run := existingToolTmux(t, home, tmux)
		run("new-session", "-d", "-s", "second", "/bin/sh")
		run("new-window", "-d", "-t", "second", "-n", "target", "/bin/sh")
		run("split-window", "-d", "-t", "second:target", "/bin/sh")
		c := connectTest(t, s)
		c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, HostDefaults: true})
		c.kind(t, "snapshot")
		drainToolTerminal(t, c)
		// Typed into the shell, so tmux runs as the job in front and the foreground probe finds it.
		c.send(t, request{Op: "input", Data: []byte(sshprofile.ShellQuote(tmux) + " -S " + sshprofile.ShellQuote(socket) + " attach-session -t old\r")})
		var tty string
		for deadline := time.Now().Add(10 * time.Second); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
			tty = run("list-clients", "-F", "#{client_tty}")
			if tty != "" {
				break
			}
		}
		if tty == "" {
			t.Fatal("tmux client did not attach")
		}
		return run, tty
	}
	owner, ownerTTY := attach("owner-tmux")
	other, otherTTY := attach("other-tmux")
	oldSession := other("display-message", "-p", "-c", otherTTY, "#{session_id}")
	observation, registration := toolRegistration(t, s, "owner-tmux", "tmux")
	_, unrelated := toolRegistration(t, s, "other-tmux", "tmux")
	if registration.Tmux.SessionID != unrelated.Tmux.SessionID || registration.Tmux.ServerID == unrelated.Tmux.ServerID {
		t.Fatal("fixture requires duplicate tmux IDs on distinct servers")
	}
	owner("switch-client", "-c", ownerTTY, "-t", "second")
	second := owner("display-message", "-p", "-c", ownerTTY, "#{session_id}")
	awaitSnapshot := func(match func(*hosttools.Registration) bool) {
		t.Helper()
		prior := observation.Snapshot.Revision
		for deadline := time.Now().Add(10 * time.Second); time.Now().Before(deadline); time.Sleep(50 * time.Millisecond) {
			observation, registration = toolRegistration(t, s, "owner-tmux", "tmux")
			if match(&registration) && observation.Snapshot.Revision > prior {
				return
			}
		}
		t.Fatalf("focus change did not publish: %+v", registration.Tmux)
	}
	awaitSnapshot(func(r *hosttools.Registration) bool { return r.Tmux.SessionID == second })
	window := owner("display-message", "-p", "-t", "second:target", "#{window_id}")
	panes := owner("list-panes", "-t", "second:target", "-F", "#{pane_id} #{pane_active}")
	var inactive string
	for _, row := range strings.Split(panes, "\n") {
		if pane, active, ok := strings.Cut(row, " "); ok && active == "0" {
			inactive = pane
		}
	}
	if inactive == "" {
		t.Fatal("fixture needs an inactive pane")
	}
	for _, target := range []struct{ kind, id, format string }{
		{"window", window, "#{window_id}"},
		{"pane", inactive, "#{pane_id}"},
		{"session", oldSession, "#{session_id}"},
	} {
		action := toolAction("tool.tmux.select", registration)
		action.TargetKind, action.TargetID = target.kind, target.id
		if got := toolActionRequest(t, s, observation, action); got.Error != nil {
			t.Fatalf("%s %s: %+v", target.kind, target.id, got.Error)
		}
		if selected := owner("display-message", "-p", "-c", ownerTTY, target.format); selected != target.id {
			t.Fatalf("selected %s %q, want %q", target.kind, selected, target.id)
		}
		if got := other("display-message", "-p", "-c", otherTTY, "#{session_id}"); got != oldSession {
			t.Fatalf("unrelated tmux client moved: %q", got)
		}
		awaitSnapshot(func(r *hosttools.Registration) bool {
			switch target.kind {
			case "window":
				return r.Tmux.WindowID == target.id
			case "pane":
				return r.Tmux.PaneID == target.id
			default:
				return r.Tmux.SessionID == target.id
			}
		})
	}
	if nvim, err := exec.LookPath("nvim"); err == nil {
		file := filepath.Join(home, "tmux.txt")
		if err := os.WriteFile(file, []byte("tmux fixture\n"), 0600); err != nil {
			t.Fatal(err)
		}
		command := sshprofile.ShellQuote(nvim) + " -u NONE -i NONE -- " + sshprofile.ShellQuote(file)
		owner("send-keys", "-t", "old:", "-l", command)
		owner("send-keys", "-t", "old:", "Enter")
		editor, reg := toolRegistration(t, s, "owner-tmux", "nvim")
		open := toolAction("tool.nvim.open", reg)
		open.AbsoluteRemotePath = file
		open.OpenMode = "vertical_split"
		if result := toolActionRequest(t, s, editor, open); result.Error != nil {
			t.Fatalf("open in tmux Neovim: %+v", result.Error)
		}
		owner("switch-client", "-c", ownerTTY, "-t", "second")
		// The helper learns of the switch from tmux's control stream, a few milliseconds later.
		refused := false
		for deadline := time.Now().Add(4 * time.Second); !refused && time.Now().Before(deadline); time.Sleep(5 * time.Millisecond) {
			result := toolActionRequest(t, s, editor, open)
			refused = result.Error != nil && result.Error.Code == "stale_tool_identity"
		}
		if !refused {
			t.Fatal("inactive tmux editor kept accepting actions")
		}
		// The switch's own tools update lands after the refusal; the wait below must start after it.
		awaitSnapshot(func(r *hosttools.Registration) bool { return r.Tmux.SessionID == second })
	}
	toolsAfter := readToolState(t, s, observation.TerminalID).ToolsRevision
	awaitWait, waitReply := startHostWait(t, s.host, fmt.Sprintf(`{"after":0,"domains":["tools"],"toolsAfter":%d,"toolsTerminalID":%q}`, toolsAfter, observation.TerminalID))
	awaitWait()
	closer := connectTest(t, s)
	closer.send(t, request{Op: "terminate", TerminalID: observation.TerminalID})
	closer.kind(t, "terminated")
	select {
	case r := <-waitReply:
		if r.Error != nil {
			t.Fatalf("terminate wait: %+v", r)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("terminating the terminal did not wake its tools waiter")
	}
	if got := readToolState(t, s, observation.TerminalID); got.State != "unavailable" || got.Snapshot != nil {
		t.Fatalf("closed terminal retained tool context: %+v", got)
	}
}

func TestHostToolContextUpdateDoesNotAdvanceHostRevision(t *testing.T) {
	s, home := hostToolFixture(t)
	t.Setenv("TMUX", "")
	const id = "tool-revision"
	c := connectTest(t, s)
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, HostDefaults: true})
	attached := c.kind(t, "snapshot")

	s.mu.Lock()
	tools := s.terminals[id].tools
	s.mu.Unlock()
	if tools == nil {
		t.Fatal("missing owner tool bridge")
	}

	registration := hosttools.Request{
		ProcessID: attached.PID, RPCPath: "/tmp/ibudo-revision-fixture.sock",
		Address: hosttools.Address{SessionAddress: tools.Snapshot().Address, ToolKind: "nvim", ToolInstanceID: "revision-fixture", ToolGeneration: 1},
	}
	registered, err := tools.Service().RegisterOwned(registration, nil)
	if err != nil {
		t.Fatal(err)
	}
	before := readToolState(t, s, id)
	if before.Snapshot == nil || before.State != "available" {
		t.Fatal("tool registration was not visible")
	}
	if raw := toolRequest(t, s, "tools.read", map[string]string{"terminalID": id}); bytes.Contains(raw.Result, []byte("expiresInMs")) {
		t.Fatalf("tools.read still carries a lease: %s", raw.Result)
	}
	hostRevision := s.host.currentRevision()
	file := filepath.Join(home, "after.txt")
	if err := tools.Service().UpdateOwned(registered.RegistrationID, hosttools.Request{CurrentFile: &file}); err != nil {
		t.Fatal(err)
	}

	after := readToolState(t, s, id)
	if after.Snapshot == nil || after.Snapshot.Revision <= before.Snapshot.Revision ||
		len(after.Snapshot.Registrations) != 1 || after.Snapshot.Registrations[0].CurrentFile == nil ||
		*after.Snapshot.Registrations[0].CurrentFile != file {
		t.Fatalf("tool context update was not visible: %+v", after.Snapshot)
	}
	if got := s.host.currentRevision(); got != hostRevision {
		t.Fatalf("tool context update advanced host revision from %d to %d", hostRevision, got)
	}
	if after.ToolsRevision <= before.ToolsRevision {
		t.Fatalf("tool context update did not advance the tools revision: %d, %d", before.ToolsRevision, after.ToolsRevision)
	}
}

func TestServerInfoAdvertisesToolsChangeDomain(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	s.id = "tools-change-domain"
	h, err := newHostServices(s.dir, s.id)
	if err != nil {
		t.Fatal(err)
	}
	s.host, h.owner = h, s
	response := hostExchange(t, s, hostapi.Request{Version: 1, ID: "info", Method: "server.info"})
	if response.Error != nil {
		t.Fatalf("server.info error: %+v", response.Error)
	}
	var info hostapi.Info
	if err := json.Unmarshal(response.Result, &info); err != nil {
		t.Fatal(err)
	}
	if !slices.Contains(info.ChangeDomains, string(hostapi.DomainTools)) {
		t.Fatalf("server.info changeDomains = %v, want %q", info.ChangeDomains, hostapi.DomainTools)
	}
}
