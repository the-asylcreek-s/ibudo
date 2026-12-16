package remotetool

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"ibudo-remote/procinfo"
)

// ptySpawn runs its arguments on a pseudo-terminal. Ending the copy loop at end-of-file keeps
// Xcode's Python 3.9, the stock python3 on macOS, from blocking forever in select([]).
const ptySpawn = `import os, pty, sys
def read(fd):
    data = os.read(fd, 1024)
    if not data:
        raise OSError
    return data
pty.spawn(sys.argv[1:], read)`

func socketTemp(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "ibudo-tool-live-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	return dir
}
func waitSocket(t *testing.T, path string) {
	t.Helper()
	for i := 0; i < 100; i++ {
		if ownedSocket(path) {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("socket unavailable")
}
func TestNvimOpenUsesRealRPCAndTypedSplit(t *testing.T) {
	t.Parallel()
	if _, err := exec.LookPath("nvim"); err != nil {
		t.Skip("nvim unavailable")
	}
	dir := socketTemp(t)
	socket := filepath.Join(dir, "nvim.sock")
	command := exec.Command("nvim", "--clean", "--headless", "--listen", socket)
	stdin, _ := command.StdinPipe()
	if err := command.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { stdin.Close(); command.Process.Kill(); command.Wait() })
	waitSocket(t, socket)
	file := filepath.Join(dir, "quote' snow ☃ a%b#c|d$HOME[xy]*?.txt")
	if err := os.WriteFile(file, []byte("test"), 0600); err != nil {
		t.Fatal(err)
	}
	s, r := fixture(t)
	r.RPCPath = socket
	r.ProcessID = command.Process.Pid
	reg, err := s.RegisterOwned(r, nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, mode := range []string{"current_window", "vertical_split", "horizontal_split"} {
		action := Request{Method: "tool.nvim.open", Address: reg.Address, RegistrationID: reg.RegistrationID, RegistrationGeneration: reg.RegistrationGeneration, CapabilityID: reg.CapabilityID, AbsoluteRemotePath: file, OpenMode: mode}
		if err := s.Action(action); err != nil {
			t.Fatal(mode, err)
		}
		output, err := exec.Command("nvim", "--server", socket, "--remote-expr", "expand('%:p')").Output()
		if err != nil || strings.TrimSpace(string(output)) != file {
			t.Fatalf("%s: path %q, want %q (%v)", mode, output, file, err)
		}
	}
	output, err := exec.Command("nvim", "--server", socket, "--remote-expr", "winnr('$')").Output()
	if err != nil || strings.TrimSpace(string(output)) != "3" {
		t.Fatalf("split count %s %v", output, err)
	}
}
func TestTmuxActionRejectsMissingClientAndUnregisteredTarget(t *testing.T) {
	t.Parallel()
	if _, err := exec.LookPath("tmux"); err != nil {
		t.Skip("tmux unavailable")
	}
	dir := socketTemp(t)
	socket := filepath.Join(dir, "tmux.sock")
	run := func(args ...string) string {
		t.Helper()
		out, err := exec.Command("tmux", append([]string{"-u", "-S", socket}, args...)...).CombinedOutput()
		if err != nil {
			t.Fatalf("tmux %v: %s %v", args, out, err)
		}
		return strings.TrimSpace(string(out))
	}
	run("-f", "/dev/null", "new-session", "-d", "-s", "bridge", "sleep 120")
	t.Cleanup(func() { exec.Command("tmux", "-S", socket, "kill-server").Run() })
	run("split-window", "-d", "-t", "bridge", "sleep 120")
	fields := strings.Split(run("list-panes", "-t", "bridge", "-F", "#{session_id}\t#{window_id}\t#{pane_id}\t#{pid}"), "\n")
	if len(fields) != 2 {
		t.Fatalf("expected two tmux panes, got %q", fields)
	}
	f := strings.Split(fields[0], "\t")
	secondFields := strings.Split(fields[1], "\t")
	if len(f) != 4 || len(secondFields) != 4 {
		t.Fatalf("unexpected tmux pane fields: %q", fields)
	}
	second := secondFields[2]
	s, r := fixture(t)
	r.Address.ToolKind = "tmux"
	r.RPCPath = ""
	r.ProcessID = 0
	r.SocketPath = socket
	r.ClientID = "/dev/tty"
	r.Tmux = &Tmux{ServerID: f[3], SessionID: f[0], WindowID: f[1], PaneID: f[2], Targets: []Target{{Kind: "pane", ID: second, Name: second}}}
	reg, err := s.RegisterOwned(r, nil)
	if err != nil {
		t.Fatal(err)
	}
	action := Request{Method: "tool.tmux.select", Address: reg.Address, RegistrationID: reg.RegistrationID, RegistrationGeneration: reg.RegistrationGeneration, CapabilityID: reg.CapabilityID, TargetKind: "pane", TargetID: second}
	if err := s.Action(action); err == nil {
		t.Fatal("missing owning client reported success")
	}
	if got := run("display-message", "-p", "-t", second, "#{pane_active}"); got != "0" {
		t.Fatal("mutated pane without owning client")
	}
	action.TargetID = "%999999"
	if err := s.Action(action); err == nil {
		t.Fatal("unregistered target accepted")
	}
}
func TestSnapshotWireFixture(t *testing.T) {
	cwd := "/remote/project"
	file := "/remote/project/main.go"
	address := SessionAddress{"11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222", "33333333-3333-3333-3333-333333333333"}
	snapshot := Snapshot{Method: "tool.snapshot", Address: address, Revision: 1, Registrations: []Registration{{Address: Address{address, "nvim", "editor", 1}, RegistrationID: "registration-nvim", RegistrationGeneration: 1, CapabilityID: strings.Repeat("a", 64), CWD: &cwd, CurrentFile: &file, Buffers: []string{file}, Capabilities: []string{"nvim.open"}, IsCurrent: true}, {Address: Address{address, "tmux", "server", 1}, RegistrationID: "registration-tmux", RegistrationGeneration: 2, CapabilityID: strings.Repeat("b", 64), CWD: &cwd, Buffers: []string{}, Capabilities: []string{"tmux.select"}, Tmux: &Tmux{ServerID: strconv.Itoa(os.Getpid()), SessionID: "$0", WindowID: "@0", PaneID: "%0", Targets: []Target{{Kind: "pane", ID: "%0", Name: "shell"}}}, IsCurrent: true}}}
	snapshot.Registrations[1].Tmux.ServerID = "tmux-server"
	data, err := json.MarshalIndent(snapshot, "", "  ")
	if err != nil {
		t.Fatal(err)
	}
	expected, err := os.ReadFile("../../testdata/protocol-v1/tool-snapshot.json")
	if err != nil {
		t.Fatal(err)
	}
	if strings.TrimSpace(string(data)) != strings.TrimSpace(string(expected)) {
		t.Fatal("wire fixture changed")
	}
}

func TestNvimDetachedCoreUsesAttachedForegroundTUI(t *testing.T) {
	t.Parallel()
	for _, binary := range []string{"nvim", "python3"} {
		if _, err := exec.LookPath(binary); err != nil {
			t.Skip(binary + " unavailable")
		}
	}
	dir := socketTemp(t)
	report := filepath.Join(dir, "process.json")
	lua := `vim.defer_fn(function() local ui=vim.api.nvim_list_uis()[1]; local info=ui and vim.api.nvim_get_chan_info(ui.chan); vim.fn.writefile({vim.json.encode({core=vim.fn.getpid(),tui=info and info.client and info.client.attributes.pid or 0})},vim.env.IBUDO_TEST_REPORT) end,100)`
	cmd := exec.Command("python3", "-c", ptySpawn, "nvim", "--clean", "--cmd", "lua "+lua)
	cmd.Env = append(os.Environ(), "TERM=xterm-256color", "IBUDO_TEST_REPORT="+report)
	stdin, _ := cmd.StdinPipe()
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		stdin.Write([]byte("\x1b:qa!\r"))
		stdin.Close()
		done := make(chan error, 1)
		go func() { done <- cmd.Wait() }()
		select {
		case <-done:
		case <-time.After(time.Second):
			cmd.Process.Kill()
			<-done
		}
	}()
	var process struct {
		Core int `json:"core"`
		TUI  int `json:"tui"`
	}
	for i := 0; i < 100; i++ {
		data, err := os.ReadFile(report)
		if err == nil && json.Unmarshal(data, &process) == nil && process.Core > 0 {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if process.Core == 0 || process.TUI == 0 {
		t.Fatal("terminal UI unavailable")
	}
	if process.Core == process.TUI {
		t.Skip("Neovim does not split core and TUI")
	}
	core, err := procinfo.Read(process.Core)
	if err != nil || core.Foreground() {
		t.Fatalf("detached core repro missing: %+v %v", core, err)
	}
	s, r := fixture(t)
	r.ProcessID = process.Core
	r.ForegroundProcessID = process.TUI
	if _, err := s.RegisterOwned(r, nil); err != nil {
		t.Fatal(err)
	}
	if !s.Observation().Registrations[0].IsCurrent {
		t.Fatal("foreground terminal UI with detached core not current")
	}
	r.Address.ToolGeneration++
	r.ForegroundProcessID = os.Getpid()
	if _, err := s.RegisterOwned(r, nil); err != nil {
		t.Fatal(err)
	}
	if s.Observation().Registrations[0].IsCurrent {
		t.Fatal("unrelated process accepted as UI")
	}
}
