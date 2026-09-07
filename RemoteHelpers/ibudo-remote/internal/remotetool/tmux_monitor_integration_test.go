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

func TestTmuxRapidReattachKeepsOneMonitorRegistration(t *testing.T) {
	for _, name := range []string{"tmux", "python3", "bash"} {
		if _, err := exec.LookPath(name); err != nil {
			t.Skip(name + " unavailable")
		}
	}
	base := socketTemp(t)
	home := t.TempDir()
	os.Mkdir(filepath.Join(home, ".ibudo"), 0700)
	helper := filepath.Join(home, "helper")
	if out, err := exec.Command("go", "build", "-o", helper, "../../cmd/ibudo-remote").CombinedOutput(); err != nil {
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
		out, err := exec.Command("tmux", append([]string{"-S", socket}, args...)...).CombinedOutput()
		if err != nil {
			t.Fatalf("tmux %s %v", out, err)
		}
		return strings.TrimSpace(string(out))
	}
	native("-f", "/dev/null", "new-session", "-d", "-s", "main", "sleep 60")
	defer exec.Command("tmux", "-S", socket, "kill-server").Run()
	shell := exec.Command("python3", "-c", "import pty,sys; pty.spawn(sys.argv[1:])", "bash", "--noprofile", "--norc")
	shell.Env = append(os.Environ(), "TERM=xterm-256color")
	input, _ := shell.StdinPipe()
	if err := shell.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { input.Write([]byte("\x03exit\r")); input.Close(); shell.Process.Kill(); shell.Wait() }()
	attach := func() string {
		input.Write([]byte("tmux -S " + socket + " attach-session -t main\r"))
		for i := 0; i < 100; i++ {
			clients := native("list-clients", "-F", "#{client_tty}")
			if clients != "" {
				return clients
			}
			time.Sleep(20 * time.Millisecond)
		}
		t.Fatal("client missing")
		return ""
	}
	tty := attach()
	startMonitor := func() *exec.Cmd {
		cmd := exec.Command(helper, "internal-tmux-monitor", tty)
		cmd.Env = append(os.Environ(), "HOME="+home, "IBUDO_REMOTE_TOOL_CHANNEL="+derived, "TMUX="+socket+",0,0")
		if err := cmd.Start(); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { cmd.Process.Kill(); cmd.Wait() })
		return cmd
	}
	startMonitor()
	for i := 0; i < 100 && len(s.Current().Registrations) == 0; i++ {
		time.Sleep(20 * time.Millisecond)
	}
	if count := len(s.Current().Registrations); count != 1 {
		t.Fatalf("initial registrations %d", count)
	}
	initialID := s.Current().Registrations[0].RegistrationID
	native("detach-client", "-t", tty)
	if next := attach(); next != tty {
		t.Fatalf("tty changed %s %s", tty, next)
	}
	duplicate := startMonitor()
	duplicateDone := make(chan error, 1)
	go func() { duplicateDone <- duplicate.Wait() }()
	select {
	case err := <-duplicateDone:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("duplicate monitor kept polling")
	}
	snapshot := s.Current()
	if len(snapshot.Registrations) != 1 || !snapshot.Registrations[0].IsCurrent || snapshot.Registrations[0].RegistrationID != initialID {
		t.Fatalf("reattach replaced or duplicated current provider: count=%d", len(snapshot.Registrations))
	}
}
