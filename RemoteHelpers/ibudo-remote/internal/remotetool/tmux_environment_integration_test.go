package remotetool

import (
	"bufio"
	"encoding/base64"
	"ibudo-remote/internal/ingress"
	"ibudo-remote/internal/remotecwd"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestTmuxNewSessionOnExistingServerGetsPrivateAdapter(t *testing.T) {
	for _, name := range []string{"tmux", "nvim", "bash"} {
		if _, err := exec.LookPath(name); err != nil {
			t.Skip(name + " unavailable")
		}
	}
	base := socketTemp(t)
	home := t.TempDir()
	helper := filepath.Join(home, "ibudo-remote-"+strings.Repeat("a", 64))
	build := exec.Command("go", "build", "-o", helper, "../../cmd/ibudo-remote")
	if out, err := build.CombinedOutput(); err != nil {
		t.Fatalf("build: %s %v", out, err)
	}
	runtime, err := Install(home)
	if err != nil {
		t.Fatal(err)
	}
	entry, err := ingress.Create(base)
	if err != nil {
		t.Fatal(err)
	}
	defer entry.Close()
	channel := "v1." + base64.RawURLEncoding.EncodeToString(make([]byte, 32)) + "." + base64.RawURLEncoding.EncodeToString(make([]byte, 16))
	parsed, _ := remotecwd.ParseChannel(channel)
	derived, _ := DeriveChannel(channel)
	publication, err := remotecwd.Publish(remotecwd.DefaultNamespace(home), parsed.LocatorHex(), entry.Path)
	if err != nil {
		t.Fatal(err)
	}
	defer publication.Close()
	s := New(nil)
	defer s.Close()
	if err := s.Configure(Configuration{Address: SessionAddress{"session", "pane", "connection"}, Channel: channel}); err != nil {
		t.Fatal(err)
	}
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
		command := exec.Command("tmux", append([]string{"-S", socket}, args...)...)
		command.Env = append(os.Environ(), "HOME="+home)
		out, err := command.CombinedOutput()
		if err != nil {
			t.Fatalf("tmux: %s %v", out, err)
		}
		return strings.TrimSpace(string(out))
	}
	native("-f", "/dev/null", "new-session", "-d", "-s", "baseline", "sleep 60")
	defer exec.Command("tmux", "-S", socket, "kill-server").Run()
	native("set-option", "-g", "default-shell", "/bin/bash")
	native("set-option", "-g", "remain-on-exit", "on")
	script, err := remotecwd.RenderScript(remotecwd.Bash, helper)
	if err != nil {
		t.Fatal(err)
	}
	run := func(arguments string) error {
		command := exec.Command("bash", "--noprofile", "--norc", "-c", string(script)+"\nibudo-tmux "+arguments+"\nresult=$?\n__ibudo_remote_cwd_stop_retry\nexit $result\n")
		command.Env = append(os.Environ(), "HOME="+home, "IBUDO_REMOTE_CWD_CHANNEL="+channel, "TMUX="+socket+",0,0", "TERM=xterm-256color")
		out, err := command.CombinedOutput()
		if err != nil {
			t.Logf("wrapper: %s", out)
		}
		return err
	}
	if err := run("new-session -d -s scoped 'ibudo-nvim --clean'"); err != nil {
		t.Fatal(err)
	}
	fileValue := native("show-environment", "-t", "scoped", "IBUDO_REMOTE_TOOL_CHANNEL_FILE")
	file := strings.TrimPrefix(fileValue, "IBUDO_REMOTE_TOOL_CHANNEL_FILE=")
	if filepath.Dir(file) != entry.Directory || !secureAsset(file, false) {
		t.Fatal("channel file not private ingress state")
	}
	if got := native("show-environment", "-t", "scoped", "IBUDO_REMOTE_TOOL_CHANNEL"); got != "IBUDO_REMOTE_TOOL_CHANNEL=" {
		t.Fatal("raw channel reached tmux session")
	}
	if got := native("show-environment", "-t", "scoped", "IBUDO_REMOTE_TOOL_RUNTIME"); got != "IBUDO_REMOTE_TOOL_RUNTIME="+runtime {
		t.Fatal("runtime unavailable")
	}
	for i := 0; i < 100; i++ {
		if len(s.Current().Registrations) == 1 {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if len(s.Current().Registrations) != 1 {
		t.Fatalf("nvim in new tmux session did not register: %s", native("capture-pane", "-p", "-t", "scoped"))
	}
	if _, err := exec.LookPath("zsh"); err == nil {
		native("set-option", "-g", "default-shell", "/bin/zsh")
		if err := run(`new-session -d -s absolute '"$IBUDO_REMOTE_TOOL_RUNTIME/ibudo-nvim" --clean'`); err != nil {
			t.Fatal(err)
		}
		for i := 0; i < 100; i++ {
			if len(s.Current().Registrations) == 2 {
				break
			}
			time.Sleep(20 * time.Millisecond)
		}
		if len(s.Current().Registrations) != 2 {
			t.Fatal("absolute launcher unavailable after user shell PATH changes")
		}
	}
	channel = "v1." + base64.RawURLEncoding.EncodeToString([]byte(strings.Repeat("x", 32))) + "." + base64.RawURLEncoding.EncodeToString([]byte(strings.Repeat("y", 16)))
	_ = run("new-session -Ad -s scoped")
	_ = run("attach-session -t scoped")
	if got := native("show-environment", "-t", "scoped", "IBUDO_REMOTE_TOOL_CHANNEL_FILE"); got != fileValue {
		t.Fatal("attach replaced session ownership")
	}
	data, err := os.ReadFile(file)
	if err != nil || string(data) != derived {
		t.Fatal("private channel changed")
	}
	if err := entry.Close(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(file); !os.IsNotExist(err) {
		t.Fatal("channel survived helper teardown")
	}
}
