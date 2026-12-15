package server

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"ibudo-remote/sshclient"
	"ibudo-remote/toolpath"
)

func TestSSHHelperRecordsLiveTmuxNotificationsAcrossReconnect(t *testing.T) {
	t.Parallel()
	tmux, _ := toolpath.Resolve(t.Context(), "tmux")
	if tmux == "" {
		t.Skip("tmux is required")
	}
	s, home := hostToolFixture(t)
	socket, run := existingToolTmux(t, home, tmux)
	run("set", "-g", "allow-passthrough", "on")
	pane := run("display-message", "-p", "-t", "old", "#{pane_id}")

	root, err := filepath.Abs("../../../Ibudo/remote-helpers")
	if err != nil {
		t.Fatal(err)
	}
	catalog, err := sshclient.LoadCatalog(root)
	if err != nil {
		t.Fatal(err)
	}
	artifact, err := catalog.Select(runtime.GOOS + "-" + runtime.GOARCH)
	if err != nil {
		t.Skip(err)
	}
	helper := filepath.Join(root, artifact.Path)
	installation := &sshclient.Installation{Catalog: catalog, Artifact: artifact}
	channel, err := sshclient.NewCWDChannel()
	if err != nil {
		t.Fatal(err)
	}
	defer channel.Clear()
	configuration := channel.Configuration()
	derive := exec.Command(helper, "internal-tool-channel")
	derive.Stdin = strings.NewReader(configuration)
	derived, err := derive.Output()
	if err != nil {
		t.Fatal(err)
	}

	snapshot := testSSHConnectionSnapshot()
	snapshot.State = sshConnected
	resource := snapshot.Resource
	c := &sshConnection{snapshot: snapshot}
	ref := managedTerminalReference{resource.ConnectionID, resource.Generation}
	// This PTY plays the role of SSH's data stream. There is no local tmux
	// observer. The bundled helper sees tmux over the normal authenticated IPC.
	cmd := exec.Command("/bin/sh", "-c", `
		printf '\033]9;Before tmux\007'
		read -r ready
		"$1" internal-publish-tool-route "$(tty)" "$$" || exit
		"$2" -S "$3" attach-session -t old
		exec /bin/sleep 60
	`, "fixture", helper, tmux, socket)
	cmd.Env = append(os.Environ(), "TERM=xterm-256color", "HOME="+home, "IBUDO_REMOTE_TOOL_CHANNEL="+string(derived))
	s.mu.Lock()
	s.sshConnections = map[string]*sshConnection{resource.ConnectionID: c}
	s.managedLedger = map[string]*sshConnectionSnapshot{resource.TerminalID: snapshot}
	terminal, err := s.startTerminalLocked(request{TerminalID: resource.TerminalID}, 80, 24, cmd, &ref, nil)
	s.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	launch := func(ctx context.Context, command string) (*sshHelperProcess, error) {
		transport := sshclient.Filesystem
		if command == installation.TransportCommand(sshclient.Primary) {
			transport = sshclient.Primary
		}
		cmd := exec.Command(helper, "serve", "--stdio", "--transport", string(transport))
		cmd.Env = append(os.Environ(), "HOME="+home)
		return startSSHHelperCommand(ctx, cmd)
	}
	start := func(previous string) (*sshToolBridge, func(bool)) {
		t.Helper()
		ctx, cancel := context.WithCancel(context.Background())
		h := &sshHelperSession{context: ctx, cancel: cancel}
		boot := sshHelperSnapshot{Generation: rand.Text(), SessionID: rand.Text(), State: "bootstrapping"}
		s.mu.Lock()
		c.helper = h
		s.publishSSHHelperLocked(c, boot)
		s.mu.Unlock()
		done := make(chan sshHelperFailure, 1)
		go func() {
			done <- s.runSSHHelperSession(c, h, boot, configuration, installation, launch, func() {})
		}()
		stop := func(graceful bool) {
			if graceful {
				shutdown, cancel := context.WithTimeout(ctx, time.Second)
				defer cancel()
				_, _ = h.primary.Request(shutdown, sshclient.ControlChannel, []byte(`{"method":"control.shutdown"}`))
				<-done
				h.close()
				awaitTmuxNotification(t, "helper ingress withdrawal", func() bool {
					_, err := os.Stat(filepath.Join(home, ".ibudo", "remote-cwd-v1", channel.Locator()))
					return os.IsNotExist(err)
				})
				return
			}
			h.close()
			<-done
		}
		t.Cleanup(func() {
			cancel()
			h.close()
		})
		waitSSHHelper(t, s, c, "ready", previous)
		return terminal.remoteTmuxNotifications.Load(), stop
	}

	before, stop := start("")
	if _, err := terminal.master.Write([]byte("ready\n")); err != nil {
		t.Fatal(err)
	}
	var tty string
	awaitTmuxNotification(t, "remote tmux TTY", func() bool {
		tty = run("list-clients", "-f", "#{==:#{client_control_mode},0}", "-F", "#{client_tty}")
		return tty != ""
	})
	monitor := exec.Command(helper, "internal-tmux-monitor", socket, tty)
	monitor.Env = append(os.Environ(), "HOME="+home)
	if err := monitor.Start(); err != nil {
		t.Fatal(err)
	}
	monitorDone := make(chan error, 1)
	go func() { monitorDone <- monitor.Wait() }()
	t.Cleanup(func() { _ = monitor.Process.Kill() })
	awaitTmuxNotification(t, "remote observer coverage", before.tmuxCovered.Load)

	drain := func(marker string) {
		t.Helper()
		awaitTmuxNotification(t, "PTY output after OSC", func() bool {
			terminal.mu.Lock()
			defer terminal.mu.Unlock()
			snapshot, err := terminal.emu.Snapshot()
			return err == nil && strings.Contains(string(snapshot), marker)
		})
	}

	// Keep the command's echoed input distinct from its printable marker. A
	// wrapped OSC reaches both the SSH PTY and the helper's control stream.
	run("send-keys", "-t", pane, `printf '\033Ptmux;\033\033]9;Wrapped\007\033\\\nfirst-%s\n' drained`, "Enter")
	drain("first-drained")
	awaitTmuxNotification(t, "wrapped OSC row", func() bool {
		return len(notificationTmuxRows(t, s)) >= 2
	})
	stop(true)
	if before.tmuxCovered.Load() {
		t.Fatal("closed helper retained coverage")
	}

	select {
	case err := <-monitorDone:
		t.Fatalf("monitor exited during helper reconnect backoff: %v", err)
	case <-time.After(2 * time.Second):
	}
	after, stopAfter := start(before.address.RemoteCapabilitySessionID)
	defer stopAfter(false)
	awaitTmuxNotification(t, "replacement observer coverage", after.tmuxCovered.Load)
	run("send-keys", "-t", pane, `printf '\033]777;notify;Build;'; sleep .1; printf 'done\033\\\nsecond-%s\n' drained`, "Enter")
	drain("second-drained")
	awaitTmuxNotification(t, "OSC 777 row after reconnect", func() bool {
		return len(notificationTmuxRows(t, s)) >= 3
	})
	rows := notificationTmuxRows(t, s)
	if len(rows) != 3 {
		t.Fatalf("duplicate or replayed notifications: %+v", rows)
	}
	for i, expected := range []struct{ title, body string }{
		{"Build", "done"}, {"Terminal notification", "Wrapped"}, {"Terminal notification", "Before tmux"},
	} {
		row := rows[i]
		if row.Summary != expected.title || row.Message == nil || *row.Message != expected.body ||
			row.Context.PaneID == nil || *row.Context.PaneID != terminal.id ||
			row.Context.ScopeID == nil || *row.Context.ScopeID != terminal.id ||
			row.Metadata["producer_kind"] != "server" {
			t.Fatalf("unexpected notification row: %+v", row)
		}
		if i < 2 && (row.Metadata["tmux_pane_id"] != pane || row.Metadata["active"] != true) {
			t.Fatalf("missing remote tmux metadata: %+v", row)
		}
	}
}

func TestSSHNotificationAdmissionRejectsStaleGenerationAndDeduplicatesOccurrence(t *testing.T) {
	t.Parallel()
	activity, _, _ := activityFixture(t)
	address := sshclient.ToolSessionAddress{RemoteCapabilitySessionID: "helper", PaneContentID: "terminal", ConnectionGeneration: "live"}
	h := &sshHelperSession{}
	c := &sshConnection{helper: h, snapshot: &sshConnectionSnapshot{
		State: sshConnected, Resource: sshConnectionResource{ConnectionID: "connection", TerminalID: address.PaneContentID, Generation: address.ConnectionGeneration},
		Helper: &sshHelperSnapshot{SessionID: address.RemoteCapabilitySessionID, State: "ready"},
	}}
	bridge := &sshToolBridge{address: address}
	term := &terminal{id: address.PaneContentID, managed: &managedTerminalReference{"connection", address.ConnectionGeneration}}
	term.remoteTmuxNotifications.Store(bridge)
	s := &server{host: &hostServices{activity: activity}, terminals: map[string]*terminal{address.PaneContentID: term}, sshConnections: map[string]*sshConnection{"connection": c}}
	frame := func(id string, event any) sshclient.Frame {
		body, err := json.Marshal(event)
		if err != nil {
			t.Fatal(err)
		}
		return sshclient.Frame{ProtocolVersion: 1, Channel: sshclient.RemoteToolChannel, MessageKind: "event", RequestID: id, Payload: body}
	}
	cover := frame(sshclient.TmuxNotificationCoveragePrefix+rand.Text(), sshclient.TmuxNotificationCoverage{
		Method: "tool.tmux.notification_coverage", Address: address, Covered: true,
	})
	if err := bridge.accept(s, c, h, cover); err != nil {
		t.Fatal(err)
	}
	event := sshclient.TmuxNotification{
		Method: "tool.tmux.notification", Address: address, OccurrenceID: rand.Text(), TmuxPaneID: "%4", Body: "test",
	}
	id := sshclient.TmuxNotificationPrefix + event.OccurrenceID
	event.Address.ConnectionGeneration = "stale"
	if err := bridge.accept(s, c, h, frame(id, event)); err == nil {
		t.Fatal("accepted stale connection generation")
	}
	event.Address = address
	if err := bridge.accept(s, c, &sshHelperSession{}, frame(id, event)); err == nil {
		t.Fatal("accepted replaced helper")
	}
	for range 2 {
		if err := bridge.accept(s, c, h, frame(id, event)); err != nil {
			t.Fatal(err)
		}
	}
	rows := notificationTmuxRows(t, s)
	if len(rows) != 1 || rows[0].Metadata["tmux_pane_id"] != "%4" {
		t.Fatalf("expected one row for accepted occurrence: %+v", rows)
	}
}
