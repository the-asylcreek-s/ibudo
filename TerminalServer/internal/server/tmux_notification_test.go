package server

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"ibudo-remote/terminalnotification"
	"ibudo-remote/toolpath"

	"ibudo-terminal-server/internal/activity"
)

func awaitTmuxNotification(t *testing.T, description string, ready func() bool) {
	t.Helper()
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
		if ready() {
			return
		}
	}
	t.Fatalf("timed out waiting for %s", description)
}

func notificationTmuxRows(t *testing.T, s *server) []activity.Record {
	t.Helper()
	return activityRead(t, s.host.activity, "activity.history",
		`{"limit":10,"filter":{"eventType":"terminal.notification"}}`).(activity.Page).Events
}

func attachNotificationTmux(t *testing.T, s *server, home, socket, binary, id, session string, run func(...string) string) string {
	t.Helper()
	existing := strings.Fields(run("list-clients", "-F", "#{client_tty}"))
	_, err := s.get(request{Backend: "ghostty", TerminalID: id, HostDefaults: true, Command: &launchCommand{
		Kind:      "direct",
		Arguments: []string{"/bin/sh", "-c", `"$@" ; exec /bin/sleep 60`, "fixture", binary, "-S", socket, "attach-session", "-t", session},
	}}, 80, 24)
	if err != nil {
		t.Fatal(err)
	}

	var tty string
	awaitTmuxNotification(t, "PTY client in "+session, func() bool {
		for _, row := range strings.Split(run("list-clients", "-F", "#{client_control_mode} #{session_name} #{client_tty}"), "\n") {
			if value, ok := strings.CutPrefix(row, "0 "+session+" "); ok && !slices.Contains(existing, value) {
				tty = value
				return true
			}
		}
		return false
	})
	helper := exec.Command(filepath.Join(home, ".ibudo", "tool-helper"), "internal-tmux-monitor", socket, tty)
	helper.Env = append(os.Environ(), "HOME="+home)
	if err := helper.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = helper.Process.Kill(); _ = helper.Wait() })
	toolRegistration(t, s, id, "tmux")
	awaitTmuxNotification(t, "control client in "+session, func() bool {
		rows := run("list-clients", "-F", "#{client_control_mode} #{session_name}")
		return strings.Contains("\n"+rows+"\n", "\n1 "+session+"\n")
	})
	return tty
}

func TestTmuxNotificationLinkedWindowsAndOwnerFocus(t *testing.T) {
	t.Parallel()
	binary, _ := toolpath.Resolve(t.Context(), "tmux")
	if binary == "" {
		t.Skip("tmux is required")
	}
	s, home := hostToolFixture(t)
	socket, run := existingToolTmux(t, home, binary)
	pane := run("display-message", "-p", "-t", "old", "#{pane_id}")
	window := run("display-message", "-p", "-t", "old", "#{window_id}")
	run("new-window", "-t", "old", "-n", "other", "/bin/sh")
	uniquePane := run("new-session", "-d", "-P", "-F", "#{pane_id}", "-s", "linked", "/bin/sh")
	run("link-window", "-s", "old:"+window, "-t", "linked:")
	run("select-window", "-t", "linked:"+window)

	attachNotificationTmux(t, s, home, socket, binary, "a-background-owner", "old", run)
	attachNotificationTmux(t, s, home, socket, binary, "z-visible-owner", "linked", run)
	// Two identical emissions must produce two rows. The two control clients
	// both see these bytes, and each OSC spans multiple output notifications.
	run("send-keys", "-t", pane, `printf '\033]777;notify;Build;'; sleep .15; printf 'part\033\\'; printf '\033]777;notify;Build;part\033\\'`, "Enter")
	awaitTmuxNotification(t, "linked-window rows", func() bool { return len(notificationTmuxRows(t, s)) >= 2 })

	second := run("split-window", "-d", "-P", "-F", "#{pane_id}", "-t", pane, "/bin/sh")
	run("select-pane", "-t", second)
	run("send-keys", "-t", pane, `printf '\033]777;notify;Inactive;part\007'`, "Enter")
	awaitTmuxNotification(t, "inactive pane row", func() bool { return len(notificationTmuxRows(t, s)) >= 3 })
	run("send-keys", "-t", uniquePane, `printf '\033]777;notify;Other window;part\007'`, "Enter")
	awaitTmuxNotification(t, "row from session-only window", func() bool { return len(notificationTmuxRows(t, s)) >= 4 })
	rows := notificationTmuxRows(t, s)
	if len(rows) != 4 {
		t.Fatalf("expected four emissions, got %+v", rows)
	}
	for _, row := range rows {
		expectedPane := pane
		if row.Summary == "Other window" {
			expectedPane = uniquePane
		}
		if row.Metadata["tmux_pane_id"] != expectedPane || row.Metadata["producer_kind"] != "server" ||
			row.Context.PaneID == nil || *row.Context.PaneID != "z-visible-owner" ||
			row.Context.ScopeID == nil || *row.Context.ScopeID != "z-visible-owner" ||
			row.Message == nil || *row.Message != "part" || row.Metadata["active"] != (row.Summary == "Build") {
			t.Errorf("unexpected tmux row: %+v", row)
		}
	}
}

func TestTmuxNotificationPassthrough(t *testing.T) {
	t.Parallel()
	binary, _ := toolpath.Resolve(t.Context(), "tmux")
	if binary == "" {
		t.Skip("tmux is required")
	}
	for _, scenario := range []struct {
		passthrough string
		clients     int
	}{{"off", 1}, {"on", 1}, {"on", 2}} {
		t.Run(fmt.Sprintf("%s/%d", scenario.passthrough, scenario.clients), func(t *testing.T) {
			s, home := hostToolFixture(t)
			socket, run := existingToolTmux(t, home, binary)
			run("set", "-g", "allow-passthrough", scenario.passthrough)
			var clients []*terminal
			for i := range scenario.clients {
				id := fmt.Sprintf("owner-%d", i)
				attachNotificationTmux(t, s, home, socket, binary, id, "old", run)
				s.mu.Lock()
				clients = append(clients, s.terminals[id])
				s.mu.Unlock()
			}
			awaitTmuxNotification(t, "observer coverage for every PTY", func() bool {
				for _, client := range clients {
					if !client.tmuxNotificationCovered.Load() {
						return false
					}
				}
				return true
			})
			pane := run("display-message", "-p", "-t", "old", "#{pane_id}")
			// The printable marker follows the wrapped OSC in each PTY output stream.
			run("send-keys", "-t", pane, `printf '\033Ptmux;\033\033]9;Wrapped\007\033\\\nwrapped-%s\n' drained`, "Enter")
			for _, client := range clients {
				awaitTmuxNotification(t, "PTY output after wrapper", func() bool {
					client.mu.Lock()
					defer client.mu.Unlock()
					snapshot, err := client.emu.Snapshot()
					return err == nil && strings.Contains(string(snapshot), "wrapped-drained")
				})
			}
			awaitTmuxNotification(t, "wrapped notification", func() bool {
				return len(notificationTmuxRows(t, s)) > 0
			})
			rows := notificationTmuxRows(t, s)
			if len(rows) != 1 || rows[0].Metadata["tmux_pane_id"] != pane ||
				rows[0].Message == nil || *rows[0].Message != "Wrapped" {
				t.Fatalf("expected one observer row, got %+v", rows)
			}
			if scenario.passthrough == "on" && scenario.clients == 1 {
				n := &s.tmuxNotifications
				n.mu.Lock()
				var done <-chan struct{}
				for _, group := range n.servers {
					for _, stream := range group.streams {
						stream.cancel()
						done = stream.done
					}
				}
				n.mu.Unlock()
				select {
				case <-done:
				case <-time.After(5 * time.Second):
					t.Fatal("observer did not stop")
				}
				run("send-keys", "-t", pane, `printf '\033Ptmux;\033\033]9;Fallback\007\033\\'`, "Enter")
				awaitTmuxNotification(t, "outer PTY notification after observer stops", func() bool {
					return len(notificationTmuxRows(t, s)) == 2
				})
				row := notificationTmuxRows(t, s)[0]
				if row.Metadata["tmux_pane_id"] != nil || row.Message == nil || *row.Message != "Fallback" {
					t.Fatalf("expected outer PTY fallback row, got %+v", row)
				}
			}
		})
	}
}

func TestTmuxNotificationObserverStops(t *testing.T) {
	t.Parallel()
	binary, _ := toolpath.Resolve(t.Context(), "tmux")
	if binary == "" {
		t.Skip("tmux is required")
	}
	for _, reason := range []string{"unregister", "tmux exit"} {
		t.Run(reason, func(t *testing.T) {
			s, home := hostToolFixture(t)
			socket, run := existingToolTmux(t, home, binary)
			tty := attachNotificationTmux(t, s, home, socket, binary, "lifecycle-owner", "old", run)
			n := &s.tmuxNotifications
			n.mu.Lock()
			var done <-chan struct{}
			for _, group := range n.servers {
				for _, stream := range group.streams {
					done = stream.done
				}
			}
			n.mu.Unlock()
			if done == nil {
				t.Fatal("observer missing")
			}

			if reason == "unregister" {
				run("detach-client", "-t", tty)
			} else {
				run("kill-server")
			}
			select {
			case <-done:
			case <-time.After(5 * time.Second):
				t.Fatalf("observer did not exit after %s", reason)
			}
			awaitTmuxNotification(t, "registration removal", func() bool {
				n.mu.Lock()
				defer n.mu.Unlock()
				return len(n.servers) == 0
			})
		})
	}
}

func TestTmuxNotificationDecodeSplitOutput(t *testing.T) {
	t.Parallel()
	parser := terminalnotification.NewTmuxParser()
	var events [][2]string
	emit := func(title, body string) { events = append(events, [2]string{title, body}) }
	for _, escaped := range []string{`\033]777;notify;Café;`, `line\134path\033`, `\134`,
		`\033Ptm`, `ux;\033`, `\033]777;notify;Wrapped;Café\033`, `\033\134\033`, `\134`} {
		parser.Consume(terminalnotification.DecodeTmuxOutput(escaped), emit)
	}
	if len(events) != 2 || events[0] != [2]string{"Café", `line\path`} ||
		events[1] != [2]string{"Wrapped", "Café"} {
		t.Fatalf("notifications: %+v", events)
	}
}
