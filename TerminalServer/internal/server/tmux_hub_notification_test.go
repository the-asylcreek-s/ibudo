package server

import (
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"ibudo-remote/toolpath"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/sshprofile"
)

func awaitTmuxNotification(t *testing.T, description string, ready func() bool) {
	t.Helper()
	for deadline := time.Now().Add(10 * time.Second); time.Now().Before(deadline); time.Sleep(10 * time.Millisecond) {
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

// attachNotificationTmux runs a tmux client of session in a new owner terminal, the way a user
// types it into their shell, and waits until the hub watches the session for it. It returns the
// client's TTY and the terminal.
func attachNotificationTmux(t *testing.T, s *server, socket, binary, id, session string, run func(...string) string) (string, *terminal) {
	t.Helper()
	existing := strings.Fields(run("list-clients", "-F", "#{client_tty}"))
	c := connectTest(t, s)
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, HostDefaults: true})
	c.kind(t, "snapshot")
	drainToolTerminal(t, c)
	c.send(t, request{Op: "input", Data: []byte(sshprofile.ShellQuote(binary) + " -S " + sshprofile.ShellQuote(socket) + " attach-session -t " + session + "\r")})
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
	s.mu.Lock()
	terminal := s.terminals[id]
	s.mu.Unlock()
	awaitTmuxNotification(t, "coverage of "+id, terminal.tmuxNotificationCovered.Load)
	return tty, terminal
}

func tmuxBinary(t *testing.T) string {
	t.Helper()
	binary, _ := toolpath.Resolve(t.Context(), "tmux")
	if binary == "" {
		t.Skip("tmux is required")
	}
	return binary
}

func TestTmuxNotificationLinkedWindowsAndOwnerFocus(t *testing.T) {
	t.Parallel()
	binary := tmuxBinary(t)
	s, home := hostToolFixture(t)
	socket, run := existingToolTmux(t, home, binary)
	pane := run("display-message", "-p", "-t", "old", "#{pane_id}")
	window := run("display-message", "-p", "-t", "old", "#{window_id}")
	run("new-window", "-t", "old", "-n", "other", "/bin/sh")
	uniquePane := run("new-session", "-d", "-P", "-F", "#{pane_id}", "-s", "linked", "/bin/sh")
	run("link-window", "-s", "old:"+window, "-t", "linked:")
	run("select-window", "-t", "linked:"+window)

	attachNotificationTmux(t, s, socket, binary, "a-background-owner", "old", run)
	attachNotificationTmux(t, s, socket, binary, "z-visible-owner", "linked", run)
	// Two identical emissions must produce two rows, though both control clients see these
	// bytes and each OSC spans multiple output notifications.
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

// With passthrough tmux also forwards the sequence to every outer PTY; only the hub's report counts.
func TestTmuxNotificationPassthrough(t *testing.T) {
	t.Parallel()
	binary := tmuxBinary(t)
	for _, scenario := range []struct {
		passthrough string
		clients     int
	}{{"off", 1}, {"on", 1}, {"on", 2}} {
		t.Run(fmt.Sprintf("%s/%d", scenario.passthrough, scenario.clients), func(t *testing.T) {
			s, home := hostToolFixture(t)
			socket, run := existingToolTmux(t, home, binary)
			run("set", "-g", "allow-passthrough", scenario.passthrough)
			var terminals []*terminal
			for i := range scenario.clients {
				_, terminal := attachNotificationTmux(t, s, socket, binary, fmt.Sprintf("owner-%d", i), "old", run)
				terminals = append(terminals, terminal)
			}
			pane := run("display-message", "-p", "-t", "old", "#{pane_id}")
			// The printable marker follows the wrapped OSC in each PTY output stream.
			run("send-keys", "-t", pane, `printf '\033Ptmux;\033\033]9;Wrapped\007\033\\\nwrapped-%s\n' drained`, "Enter")
			for _, terminal := range terminals {
				awaitTmuxNotification(t, "PTY output after wrapper", func() bool {
					terminal.mu.Lock()
					defer terminal.mu.Unlock()
					snapshot, err := terminal.emu.Snapshot()
					return err == nil && strings.Contains(string(snapshot), "wrapped-drained")
				})
			}
			awaitTmuxNotification(t, "wrapped notification", func() bool { return len(notificationTmuxRows(t, s)) > 0 })
			rows := notificationTmuxRows(t, s)
			if len(rows) != 1 || rows[0].Metadata["tmux_pane_id"] != pane ||
				rows[0].Message == nil || *rows[0].Message != "Wrapped" {
				t.Fatalf("expected one observer row, got %+v", rows)
			}
		})
	}
}

// Once the watch ends, coverage is withdrawn and the PTY's own sequences count again.
func TestTmuxNotificationCoverageEndsWithTheWatch(t *testing.T) {
	t.Parallel()
	binary := tmuxBinary(t)
	for _, reason := range []string{"detach", "tmux exit"} {
		t.Run(reason, func(t *testing.T) {
			s, home := hostToolFixture(t)
			socket, run := existingToolTmux(t, home, binary)
			tty, terminal := attachNotificationTmux(t, s, socket, binary, "lifecycle-owner", "old", run)

			if reason == "detach" {
				run("detach-client", "-t", tty)
			} else {
				run("kill-server")
			}
			awaitTmuxNotification(t, "coverage withdrawn", func() bool { return !terminal.tmuxNotificationCovered.Load() })
			// The hub is shared by the whole process, so streams of parallel tests show up here too.
			awaitTmuxNotification(t, "stream forgotten", func() bool {
				n := &s.tmuxNotifications
				n.mu.Lock()
				defer n.mu.Unlock()
				for stream := range n.streams {
					if filepath.Base(stream.server.Socket) == filepath.Base(socket) {
						return false
					}
				}
				return true
			})

			// The shell is back in front, and an OSC it prints reaches the PTY parser.
			c := connectTest(t, s)
			c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "lifecycle-owner", HostDefaults: true})
			c.kind(t, "snapshot")
			drainToolTerminal(t, c)
			c.send(t, request{Op: "input", Data: []byte(`printf '\033]9;Fallback\007'` + "\r")})
			awaitTmuxNotification(t, "outer PTY notification", func() bool { return len(notificationTmuxRows(t, s)) == 1 })
			row := notificationTmuxRows(t, s)[0]
			if row.Metadata["tmux_pane_id"] != nil || row.Message == nil || *row.Message != "Fallback" {
				t.Fatalf("expected the outer PTY row, got %+v", row)
			}
		})
	}
}
