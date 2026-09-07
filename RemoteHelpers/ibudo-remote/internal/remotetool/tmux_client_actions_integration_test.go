package remotetool

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestTmuxActionsNavigateOwningClientAcrossHiddenWindows(t *testing.T) {
	for _, name := range []string{"tmux", "python3"} {
		if _, err := exec.LookPath(name); err != nil {
			t.Skip(name + " unavailable")
		}
	}
	for _, flags := range []string{"", "active-pane"} {
		t.Run("flags="+flags, func(t *testing.T) {
			base := socketTemp(t)
			socket := filepath.Join(base, "tmux.sock")
			native := func(args ...string) string {
				t.Helper()
				out, err := exec.Command("tmux", append([]string{"-u", "-S", socket}, args...)...).CombinedOutput()
				if err != nil {
					t.Fatalf("tmux %s %v", out, err)
				}
				return strings.TrimSpace(string(out))
			}
			native("-f", "/dev/null", "new-session", "-d", "-s", "source", "sleep 60")
			defer exec.Command("tmux", "-S", socket, "kill-server").Run()
			source := native("display-message", "-p", "-t", "source", "#{pane_id}")
			native("new-session", "-d", "-s", "destination", "sleep 60")
			session := native("display-message", "-p", "-t", "destination", "#{session_id}")
			native("new-window", "-d", "-t", "destination", "-n", "hidden", "sleep 60")
			native("split-window", "-d", "-t", "destination:hidden", "sleep 60")
			target := strings.Split(native("list-panes", "-t", "destination:hidden", "-F", "#{window_id}\t#{pane_id}"), "\n")
			parts := strings.Split(target[len(target)-1], "\t")
			window, pane := parts[0], parts[1]
			clients := map[string]bool{}
			attach := func(clientFlags string) string {
				args := []string{"-c", "import pty,sys; pty.spawn(sys.argv[1:])", "tmux", "-S", socket, "attach-session", "-t", "source"}
				if clientFlags != "" {
					args = append(args, "-f", clientFlags)
				}
				cmd := exec.Command("python3", args...)
				cmd.Env = append(os.Environ(), "TERM=xterm-256color")
				input, _ := cmd.StdinPipe()
				if err := cmd.Start(); err != nil {
					t.Fatal(err)
				}
				t.Cleanup(func() { input.Close(); cmd.Process.Kill(); cmd.Wait() })
				for i := 0; i < 100; i++ {
					for _, tty := range strings.Split(native("list-clients", "-F", "#{client_tty}"), "\n") {
						if tty != "" && !clients[tty] {
							clients[tty] = true
							return tty
						}
					}
					time.Sleep(20 * time.Millisecond)
				}
				t.Fatal("client missing")
				return ""
			}
			owner := attach(flags)
			other := attach("")
			t.Setenv("TMUX", socket+",0,0")
			context, err := tmuxContext(owner)
			if err != nil {
				t.Fatal(err)
			}
			s, r := fixture(t)
			r.Address.ToolKind = "tmux"
			r.ProcessID = 0
			r.RPCPath = ""
			r.SocketPath = context.SocketPath
			r.ClientID = owner
			r.Tmux = context.Tmux
			r.Tmux.Targets = append(r.Tmux.Targets, Target{Kind: "pane", ID: pane, Name: "pane"}, Target{Kind: "window", ID: window, Name: "window"})
			value, err := s.Apply(r)
			if err != nil {
				t.Fatal(err)
			}
			reg := value.(Registration)
			t.Setenv("LC_ALL", "C")
			t.Setenv("LC_CTYPE", "C")
			t.Setenv("LANG", "C")
			t.Setenv("TERM", "")
			for _, selection := range []Target{{Kind: "pane", ID: pane, Name: "pane"}, {Kind: "window", ID: window, Name: "window"}, {Kind: "session", ID: session, Name: "session"}} {
				native("switch-client", "-c", owner, "-t", source)
				action := Request{Method: "tool.tmux.select", Address: reg.Address, RegistrationID: reg.RegistrationID, RegistrationGeneration: reg.RegistrationGeneration, CapabilityID: reg.CapabilityID, TargetKind: selection.Kind, TargetID: selection.ID}
				os.Unsetenv("TMUX")
				if err := s.Action(action); err != nil {
					t.Fatal(selection.Kind, err)
				}
				actual, err := owningTmuxClientFields(native("list-clients", "-F", tmuxClientFormat), owner)
				if err != nil {
					t.Fatal(err)
				}
				index := map[string]int{"session": 1, "window": 2, "pane": 3}[selection.Kind]
				if actual[index] != selection.ID {
					t.Fatalf("%s returned success without moving owning client: got %s want %s", selection.Kind, actual[index], selection.ID)
				}
				otherState, err := owningTmuxClientFields(native("list-clients", "-F", tmuxClientFormat), other)
				if err != nil || otherState[1] == session {
					t.Fatal("moved unrelated client")
				}
				t.Setenv("TMUX", socket+",0,0")
				observed, err := tmuxContext(owner)
				if err != nil || observed.Tmux.SessionID != actual[1] || observed.Tmux.WindowID != actual[2] || observed.Tmux.PaneID != actual[3] {
					t.Fatal("reported context did not follow owning client")
				}

			}
			native("switch-client", "-c", owner, "-t", source)
			native("link-window", "-d", "-s", "destination:hidden", "-t", "source:1")
			linked, err := tmuxContext(owner)
			if err != nil {
				t.Fatal(err)
			}
			linked.Tmux.Targets = append(linked.Tmux.Targets, Target{Kind: "pane", ID: pane, Name: "pane"})
			update := Request{Method: "tool.context.update", Address: reg.Address, RegistrationID: reg.RegistrationID, RegistrationGeneration: reg.RegistrationGeneration, CapabilityID: reg.CapabilityID, Sequence: 1, Tmux: linked.Tmux, CWD: linked.CWD}
			if _, err := s.Apply(update); err != nil {
				t.Fatal(err)
			}
			action := Request{Method: "tool.tmux.select", Address: reg.Address, RegistrationID: reg.RegistrationID, RegistrationGeneration: reg.RegistrationGeneration, CapabilityID: reg.CapabilityID, TargetKind: "pane", TargetID: pane}
			if err := s.Action(action); err != nil {
				t.Fatal(err)
			}
			selected, err := owningTmuxClientFields(native("list-clients", "-F", tmuxClientFormat), owner)
			if err != nil || selected[1] != linked.Tmux.SessionID || selected[3] != pane {
				t.Fatal("linked target moved to differently labeled session")
			}
			native("detach-client", "-t", owner)
			if err := s.Action(action); err == nil {
				t.Fatal("detached owning client reported success")
			}

		})
	}
}
