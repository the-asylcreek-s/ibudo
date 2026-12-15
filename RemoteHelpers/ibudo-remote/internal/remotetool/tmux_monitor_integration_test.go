package remotetool

import (
	"bufio"
	"encoding/base64"
	"encoding/json"
	"ibudo-remote/internal/ingress"
	"ibudo-remote/internal/remotecwd"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// Reattach registration took up to 3.2 s with eight concurrent test processes.
const registrationPolls = 2000 // 10 s at 5 ms

func TestNativeTmuxHooksRegisterDeduplicateDetachAndReattach(t *testing.T) {
	for _, name := range []string{"tmux", "python3", "bash"} {
		if _, err := exec.LookPath(name); err != nil {
			t.Skip(name + " unavailable")
		}
	}
	base := socketTemp(t)
	home := t.TempDir()
	os.Mkdir(filepath.Join(home, ".ibudo"), 0700)
	helper := filepath.Join(home, "helper")
	if out, err := exec.Command("go", "build", "-tags", "ibudo_test_path", "-o", helper, "../../cmd/ibudo-remote").CombinedOutput(); err != nil {
		t.Fatalf("build %s %v", out, err)
	}
	entry, err := ingress.Create(base)
	if err != nil {
		t.Fatal(err)
	}
	defer entry.Close()
	s, _ := fixture(t)
	raw := "v1." + base64.RawURLEncoding.EncodeToString(make([]byte, 32)) + "." + base64.RawURLEncoding.EncodeToString(make([]byte, 16))
	channel, _ := remotecwd.ParseChannel(raw)
	derived, _ := DeriveChannel(raw)
	publication, err := remotecwd.Publish(remotecwd.DefaultNamespace(home), channel.LocatorHex(), entry.Path)
	if err != nil {
		t.Fatal(err)
	}
	defer publication.Close()
	go func() {
		for {
			c, err := entry.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				c.SetDeadline(time.Now().Add(time.Second))
				reader := bufio.NewReaderSize(c, MaximumBytes)
				line, err := reader.ReadSlice('\n')
				if err == nil {
					s.Handle(c, line, reader)
				}
			}()
		}
	}()
	socket := filepath.Join(base, "tmux.sock")
	native := func(args ...string) string {
		t.Helper()
		cmd := exec.Command("tmux", append([]string{"-S", socket}, args...)...)
		cmd.Env = append(os.Environ(), "HOME="+home)
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("tmux %s %v", out, err)
		}
		return strings.TrimSpace(string(out))
	}
	native("-f", "/dev/null", "new-session", "-d", "-s", "main", "sleep 60")
	defer exec.Command("tmux", "-S", socket, "kill-server").Run()
	shell := exec.Command("python3", "-c", ptySpawn, "bash", "--noprofile", "--norc")
	shell.Env = append(os.Environ(), "TERM=xterm-256color", "HOME="+home, "IBUDO_REMOTE_TOOL_CHANNEL="+derived)
	input, _ := shell.StdinPipe()
	if err := shell.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { input.Write([]byte("\x03exit\r")); input.Close(); shell.Process.Kill(); shell.Wait() }()
	attach := func() string {
		input.Write([]byte(helper + " internal-publish-tool-route \"$(tty)\" $$; tmux -S " + socket + " attach-session -t main\r"))
		for i := 0; i < registrationPolls; i++ {
			clients := native("list-clients", "-F", "#{client_tty}")
			if clients != "" {
				return clients
			}
			time.Sleep(5 * time.Millisecond)
		}
		t.Fatal("client missing")
		return ""
	}
	plugin, _ := filepath.Abs("../../../../Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux")
	native("run-shell", plugin)
	tty := attach()
	for i := 0; i < registrationPolls && len(s.Current().Registrations) == 0; i++ {
		time.Sleep(5 * time.Millisecond)
	}
	if count := len(s.Current().Registrations); count != 1 {
		pid, e := tmuxClientPID(socket, tty)
		value, re := channelForTTY(home, tty, pid)
		t.Logf("route pid=%d err=%v channel=%t err=%v", pid, e, value != "", re)
		for _, path := range []string{filepath.Join(home, ".ibudo"), routeDirectory(home), routePath(home, tty)} {
			info, err := os.Lstat(path)
			t.Logf("route file %s %v %v", path, info, err)
		}
		data, _ := os.ReadFile(routePath(home, tty))
		var route ttyRoute
		json.Unmarshal(data, &route)
		start, se := processStart(route.ShellPID)
		t.Logf("shell=%d start=%q saved=%q err=%v ancestor=%v", route.ShellPID, start, route.ShellStart, se, processDescendsFrom(pid, route.ShellPID))
		t.Fatalf("initial registrations %d", count)
	}
	initialID := s.Current().Registrations[0].RegistrationID
	for i := 0; i < 4; i++ {
		native("run-shell", plugin+" __remote")
	}
	time.Sleep(300 * time.Millisecond)
	if current := s.Current().Registrations; len(current) != 1 || current[0].RegistrationID != initialID {
		t.Fatal("duplicate hooks replaced registration")
	}
	native("detach-client", "-t", tty)
	for i := 0; i < registrationPolls && len(s.Current().Registrations) != 0; i++ {
		time.Sleep(5 * time.Millisecond)
	}
	if len(s.Current().Registrations) != 0 {
		t.Fatal("detached registration retained")
	}
	if next := attach(); next != tty {
		t.Fatalf("tty changed %s %s", tty, next)
	}
	for i := 0; i < registrationPolls && len(s.Current().Registrations) == 0; i++ {
		time.Sleep(5 * time.Millisecond)
	}
	current := s.Current().Registrations
	if len(current) != 1 || current[0].RegistrationID == initialID {
		t.Fatal("reattach did not obtain fresh registration")
	}
	if _, err := exec.LookPath("nvim"); err != nil {
		t.Skip("nvim unavailable")
	}
	nvimPlugin, _ := filepath.Abs("../../../../Ibudo/tool-integrations/ibudo.nvim")
	config := filepath.Join(home, "init.lua")
	os.WriteFile(config, []byte("vim.opt.rtp:prepend("+strconv.Quote(nvimPlugin)+"); vim.fn.bufadd('/'); require('ibudo').setup()"), 0600)
	file := filepath.Join(home, "sample.txt")
	os.WriteFile(file, []byte("sample"), 0600)
	native("set-environment", "-g", "IBUDO_REMOTE_TOOL_HELPER", "/usr/bin/false")
	native("set-environment", "-g", "IBUDO_REMOTE_TOOL_CHANNEL", "stale-inherited-channel")
	native("set-environment", "-g", "IBUDO_SOCKET_PATH", "/stale-local.sock")
	native("new-session", "-d", "-s", "editor", "nvim -u "+config+" "+file)
	editorPane := native("display-message", "-p", "-t", "editor", "#{pane_id}")
	if _, err := tmuxPaneChannel(home, socket, editorPane); err == nil {
		t.Fatal("unattached pane obtained channel")
	}
	native("switch-client", "-c", tty, "-t", "editor")
	t.Setenv("HOME", home)
	t.Setenv("TMUX", socket+",0,0")
	t.Setenv("TMUX_PANE", editorPane)
	t.Setenv("IBUDO_REMOTE_TOOL_CHANNEL", "stale-inherited-channel")
	if got, err := ChannelFromEnvironment(home); err != nil || got != derived {
		t.Fatalf("live owner did not replace inherited channel: %v", err)
	}
	for i := 0; i < 1400 && len(s.Current().Registrations) < 2; i++ {
		time.Sleep(5 * time.Millisecond)
	}
	if len(s.Current().Registrations) != 2 {
		t.Fatalf("native nvim did not register: %s", native("capture-pane", "-p", "-t", "editor"))
	}
	var beforeNvimID string
	for _, entry := range s.Current().Registrations {
		if entry.Address.ToolKind == "nvim" {
			beforeNvimID = entry.RegistrationID
		}
	}
	native("send-keys", "-t", "editor", ":lua require('ibudo').unload(); require('ibudo').setup()", "Enter")
	// The fresh registration can land before the unloaded one is removed, so wait for both.
	count := 0
	nvimReloaded, tmuxOnEditor := false, false
	for i := 0; i < 1000; i++ {
		nvimReloaded, tmuxOnEditor = false, false
		count = 0
		for _, entry := range s.Current().Registrations {
			if entry.Address.ToolKind == "nvim" {
				count++
				if entry.RegistrationID != beforeNvimID && entry.CurrentFile != nil {
					nvimReloaded = true
				}
			}
			if entry.Tmux != nil && entry.Tmux.PaneID == editorPane {
				tmuxOnEditor = true
			}
		}
		if nvimReloaded && tmuxOnEditor && count == 1 {
			break
		}
		time.Sleep(5 * time.Millisecond)
	}
	if !nvimReloaded || !tmuxOnEditor || count != 1 {
		t.Fatalf("reload editor reloaded=%t tmux=%t registrations=%d", nvimReloaded, tmuxOnEditor, count)
	}
	originalPath := os.Getenv("PATH")
	t.Setenv("PATH", "/usr/bin:/bin")
	for _, entry := range s.Current().Registrations {
		if entry.Address.ToolKind == "nvim" {
			if entry.CurrentFile == nil {
				t.Fatal("editor missing current file")
			}
			if err := s.Action(Request{Method: "tool.nvim.open", Address: entry.Address, RegistrationID: entry.RegistrationID, RegistrationGeneration: entry.RegistrationGeneration, CapabilityID: entry.CapabilityID, AbsoluteRemotePath: *entry.CurrentFile}); err != nil {
				t.Fatalf("unique owner action rejected: %v", err)
			}
		}
	}
	t.Setenv("PATH", originalPath)
	second := exec.Command("python3", "-c", ptySpawn, "bash", "--noprofile", "--norc")
	second.Env = append(os.Environ(), "HOME="+home, "TERM=xterm-256color", "TMUX=", "TMUX_PANE=", "IBUDO_REMOTE_TOOL_CHANNEL="+derived)
	secondInput, _ := second.StdinPipe()
	if err := second.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { secondInput.Close(); second.Process.Kill(); second.Wait() }()
	secondInput.Write([]byte(helper + " internal-publish-tool-route \"$(tty)\" $$; tmux -S " + socket + " attach-session -t editor\r"))
	for i := 0; i < 400; i++ {
		if len(strings.Fields(native("list-clients", "-F", "#{client_tty}"))) == 2 {
			break
		}
		time.Sleep(5 * time.Millisecond)
	}
	if _, err := ChannelFromEnvironment(home); err == nil {
		t.Fatal("ambiguous clients obtained inherited channel")
	}
	for _, entry := range s.Current().Registrations {
		if entry.Address.ToolKind == "nvim" {
			if entry.CurrentFile == nil {
				t.Fatal("editor missing current file")
			}
			err := s.Action(Request{Method: "tool.nvim.open", Address: entry.Address, RegistrationID: entry.RegistrationID, RegistrationGeneration: entry.RegistrationGeneration, CapabilityID: entry.CapabilityID, AbsoluteRemotePath: *entry.CurrentFile})
			if err == nil {
				t.Fatal("ambiguous owner executed editor action before lease expired")
			}
		}
	}

	native("detach-client", "-t", tty)
	for i := 0; i < 400; i++ {
		if len(strings.Fields(native("list-clients", "-F", "#{client_tty}"))) == 1 {
			break
		}
		time.Sleep(5 * time.Millisecond)
	}
	if got, err := ChannelFromEnvironment(home); err != nil || got != derived {
		t.Fatalf("remaining client did not own pane: %v", err)
	}

}
