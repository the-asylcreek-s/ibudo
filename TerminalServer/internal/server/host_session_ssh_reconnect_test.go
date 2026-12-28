package server

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"

	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/sshprofile"
)

func sshReconnectArgumentsJSON(paneID string, generation *string) string {
	data, _ := json.Marshal(map[string]any{"paneID": paneID, "expectedGeneration": generation})
	return string(data)
}

// reconnectPane connects a pane of the SSH host and returns its connection.
func reconnectPane(t *testing.T, h *hostServices, profile sshprofile.Profile) (paneID string, c *sshConnection) {
	t.Helper()
	pinSessionIDs(t, h, "N1")
	if _, code := runCommand(h, "connect", "ssh.connect_profile", sshConnectArguments(profile.ID, profile.Revision)); code != "" {
		t.Fatal(code)
	}
	return "N1", waitConnectionState(t, h, "N1", sshAuthenticating)
}

func sshPaneConnections(h *hostServices, paneID string) (open *sshConnection, total int) {
	h.owner.mu.Lock()
	defer h.owner.mu.Unlock()
	for _, c := range h.owner.sshConnections {
		if c.snapshot.PaneID == paneID {
			total++
		}
	}
	return h.owner.sshConnectionForPaneLocked(paneID), total
}

func TestSSHReconnectCommandRewritesRowAndRegisters(t *testing.T) {
	t.Parallel()
	h, profile := sshConnectHost(t)
	paneID, old := reconnectPane(t, h, profile)
	generation := old.snapshot.Resource.Generation
	changeSSHConnection(h, old, func(s *sshConnectionSnapshot) { s.State, s.Error = sshFailed, "process_exited" })
	sshRowPass(t, h)
	assertRowState(t, h, paneID, sshFailed, "process_exited")

	counter := h.sessionCounter
	cursor, _, _ := h.changeWaitState(0, nil)
	if _, code := runCommand(h, "reconnect", "ssh.reconnect", sshReconnectArgumentsJSON(paneID, &generation)); code != "" {
		t.Fatal(code)
	}
	assertSSHProfilesChanged(t, h, cursor)
	if batch := lastBatch(t, h, counter); len(batch.Upserts.PaneTabs) != 1 || batch.Upserts.PaneTabs[0].ID != paneID {
		t.Fatalf("batch = %+v", batch)
	}
	resource := assertRowState(t, h, paneID, sshAccepted, "")
	if resource.Generation == generation || resource.ConnectionID == old.snapshot.Resource.ConnectionID {
		t.Fatalf("row kept the old attempt: %+v", resource)
	}
	current, total := sshPaneConnections(h, paneID)
	h.owner.mu.Lock()
	registered := current != nil && current.snapshot.Resource == *resource && old.snapshot.Closed
	h.owner.mu.Unlock()
	if !registered || total != 2 {
		t.Fatalf("new attempt not registered in place of the old: %v, %d connections", current, total)
	}

	// The same attempt named again is stale now.
	counter = h.sessionCounter
	if _, code := runCommand(h, "again", "ssh.reconnect", sshReconnectArgumentsJSON(paneID, &generation)); code != "" {
		t.Fatal(code)
	}
	if _, total := sshPaneConnections(h, paneID); h.sessionCounter != counter || total != 2 {
		t.Fatalf("a stale reconnect wrote: %d connections", total)
	}
}

func TestSSHReconnectCommandIsANoOpWhenItDoesNotApply(t *testing.T) {
	t.Parallel()
	zero, one := 0, 1
	for _, tc := range []struct {
		name  string
		state sshConnectionState
		exit  *int
		stale bool
	}{
		{"live attempt", sshAuthenticating, nil, false},
		{"connected attempt", sshConnected, nil, false},
		{"clean exit", sshDisconnected, &zero, false},
		{"newer generation", sshFailed, &one, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h, profile := sshConnectHost(t)
			paneID, c := reconnectPane(t, h, profile)
			changeSSHConnection(h, c, func(s *sshConnectionSnapshot) { s.State, s.ExitCode = tc.state, tc.exit })
			sshRowPass(t, h)
			generation := c.snapshot.Resource.Generation
			if tc.stale {
				generation = "11111111-2222-3333-4444-555555555555"
			}
			counter := h.sessionCounter
			if _, code := runCommand(h, "reconnect", "ssh.reconnect", sshReconnectArgumentsJSON(paneID, &generation)); code != "" {
				t.Fatal(code)
			}
			if _, total := sshPaneConnections(h, paneID); h.sessionCounter != counter || total != 1 {
				t.Fatalf("recorded a batch or registered: %d connections", total)
			}
		})
	}
}

func TestSSHReconnectCommandUnboundPane(t *testing.T) {
	t.Parallel()
	h, profile := sshConnectHost(t)
	// ssh1 holds a launch identity of the saved profile and no resource.
	sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = replace(payload, '9AE01BE0-9527-4A9C-A1B1-EA9895319DE3', ?) WHERE id = 'ssh1'`, profile.ID)
	someone := "11111111-2222-3333-4444-555555555555"

	counter := h.sessionCounter
	if _, code := runCommand(h, "uuid", "ssh.reconnect", sshReconnectArgumentsJSON("ssh1", &someone)); code != "" {
		t.Fatal(code)
	}
	if h.sessionCounter != counter {
		t.Fatal("a uuid for an unbound pane wrote")
	}
	if _, code := runCommand(h, "null", "ssh.reconnect", sshReconnectArgumentsJSON("ssh1", nil)); code != "" {
		t.Fatal(code)
	}
	assertRowState(t, h, "ssh1", sshAccepted, "")
	if current, _ := sshPaneConnections(h, "ssh1"); current == nil {
		t.Fatal("no connection registered")
	}
}

func TestSSHReconnectCommandRetryRegistersOnce(t *testing.T) {
	t.Parallel()
	h, profile := sshConnectHost(t)
	paneID, old := reconnectPane(t, h, profile)
	generation := old.snapshot.Resource.Generation
	changeSSHConnection(h, old, func(s *sshConnectionSnapshot) { s.State, s.Error = sshLost, "server_restarted" })
	sshRowPass(t, h)

	arguments := sshReconnectArgumentsJSON(paneID, &generation)
	first, code := runCommand(h, "retry", "ssh.reconnect", arguments)
	if code != "" {
		t.Fatal(code)
	}
	resource := *sshPaneResource(paneRowByID(t, h, paneID).Payload)
	counter := h.sessionCounter
	again, code := runCommand(h, "retry", "ssh.reconnect", arguments)
	if code != "" || again.Sequence != first.Sequence || h.sessionCounter != counter {
		t.Fatalf("retry = %+v, %q", again, code)
	}
	if current, total := sshPaneConnections(h, paneID); total != 2 || current == nil || current.snapshot.Resource != resource {
		t.Fatalf("retry registered again: %d connections", total)
	}
}

func TestSSHReconnectCommandRefusals(t *testing.T) {
	t.Parallel()
	h, profile := sshConnectHost(t)
	paneID, c := reconnectPane(t, h, profile)
	changeSSHConnection(h, c, func(s *sshConnectionSnapshot) { s.State, s.Error = sshFailed, "process_exited" })
	sshRowPass(t, h)
	generation := c.snapshot.Resource.Generation
	notUUID := "nope"
	for _, tc := range []struct{ name, arguments, code string }{
		{"missing generation", `{"paneID":"N1"}`, "invalid_request"},
		{"bad generation", sshReconnectArgumentsJSON(paneID, &notUUID), "invalid_request"},
		{"no pane id", `{"paneID":"","expectedGeneration":null}`, "invalid_request"},
		{"extra field", `{"paneID":"N1","expectedGeneration":null,"profileID":"x"}`, "invalid_request"},
		{"not an ssh pane", sshReconnectArgumentsJSON("p1", nil), "invalid_request"},
		{"unknown pane", sshReconnectArgumentsJSON("nope", nil), "pane_not_found"},
	} {
		counter := h.sessionCounter
		if _, code := runCommand(h, tc.name, "ssh.reconnect", tc.arguments); code != tc.code {
			t.Fatalf("%s: got %q, want %q", tc.name, code, tc.code)
		}
		if h.sessionCounter != counter {
			t.Fatalf("%s wrote", tc.name)
		}
	}

	sessionSQL(t, h, "UPDATE ssh_profiles SET address = '-x' WHERE id = ?", profile.ID)
	if _, code := runCommand(h, "invalid", "ssh.reconnect", sshReconnectArgumentsJSON(paneID, &generation)); code != "invalid_profile" {
		t.Fatalf("invalid profile: %q", code)
	}
	sessionSQL(t, h, "DELETE FROM ssh_profiles WHERE id = ?", profile.ID)
	if _, code := runCommand(h, "missing", "ssh.reconnect", sshReconnectArgumentsJSON(paneID, &generation)); code != "profile_not_found" {
		t.Fatalf("missing profile: %q", code)
	}
	if _, total := sshPaneConnections(h, paneID); total != 1 || !strings.Contains(paneRowByID(t, h, paneID).Payload, generation) {
		t.Fatal("a refusal changed the pane")
	}
	if _, code := runCommand(paneCreateHost(t, false), "unavailable", "ssh.reconnect", sshReconnectArgumentsJSON("ssh1", nil)); code != "ssh_unavailable" {
		t.Fatalf("without an owner: %q", code)
	}
}

func TestSSHReconnectAfterProfileUpdateWritesNewRevisionAndKeepsLaunchIdentity(t *testing.T) {
	t.Parallel()
	h, profile := sshConnectHost(t)
	paneID, old := reconnectPane(t, h, profile)
	generation := old.snapshot.Resource.Generation
	changeSSHConnection(h, old, func(s *sshConnectionSnapshot) { s.State, s.Error = sshFailed, "process_exited" })
	sshRowPass(t, h)

	var before struct {
		Context struct {
			LaunchIdentity json.RawMessage `json:"launchIdentity"`
		} `json:"sshTerminalContext"`
	}
	if err := json.Unmarshal([]byte(paneRowByID(t, h, paneID).Payload), &before); err != nil {
		t.Fatal(err)
	}

	nextRevision := profile.Revision + 1
	sessionSQL(t, h, "UPDATE ssh_profiles SET profile_revision = ? WHERE id = ?", nextRevision, profile.ID)

	if _, code := runCommand(h, "reconnect", "ssh.reconnect", sshReconnectArgumentsJSON(paneID, &generation)); code != "" {
		t.Fatal(code)
	}
	resource := assertRowState(t, h, paneID, sshAccepted, "")
	if resource.ProfileRevision != nextRevision {
		t.Fatalf("serverResource.profileRevision = %d, want %d", resource.ProfileRevision, nextRevision)
	}

	var after struct {
		Context struct {
			LaunchIdentity json.RawMessage `json:"launchIdentity"`
		} `json:"sshTerminalContext"`
	}
	if err := json.Unmarshal([]byte(paneRowByID(t, h, paneID).Payload), &after); err != nil {
		t.Fatal(err)
	}
	if string(after.Context.LaunchIdentity) != string(before.Context.LaunchIdentity) {
		t.Fatalf("launchIdentity changed: got %s, want %s", after.Context.LaunchIdentity, before.Context.LaunchIdentity)
	}
}

func TestSSHReconnectStartsInTheLastReportedFolder(t *testing.T) {
	t.Parallel()
	h, profile := sshConnectHost(t)
	paneID, c := reconnectPane(t, h, profile)
	h.owner.mu.Lock()
	h.owner.publishSSHHelperLocked(c, sshHelperSnapshot{SessionID: "session", State: "ready", CWD: &sshclient.CWDEvent{Path: "/work/app feature"}})
	h.owner.mu.Unlock()

	reconnect := func(commandID string) {
		t.Helper()
		open, _ := sshPaneConnections(h, paneID)
		generation := open.snapshot.Resource.Generation
		changeSSHConnection(h, open, func(s *sshConnectionSnapshot) { s.State = sshFailed })
		sshRowPass(t, h)
		if _, code := runCommand(h, commandID, "ssh.reconnect", sshReconnectArgumentsJSON(paneID, &generation)); code != "" {
			t.Fatal(code)
		}
	}
	startsInFolder := func() {
		t.Helper()
		resource := sshPaneResource(paneRowByID(t, h, paneID).Payload)
		waitFor(t, "the launched command to change to the folder", func() bool {
			h.owner.mu.Lock()
			defer h.owner.mu.Unlock()
			terminal := h.owner.terminals[resource.TerminalID]
			return terminal != nil && strings.Contains(strings.Join(terminal.cmd.Args, " "), "/work/app feature")
		})
	}
	reconnect("first")
	startsInFolder()

	// An attempt that cannot even be registered reports no folder of its own.
	h.owner.mu.Lock()
	dir := h.owner.dir
	h.owner.dir = filepath.Join(t.TempDir(), "missing")
	h.owner.mu.Unlock()
	reconnect("unregistered")
	h.owner.mu.Lock()
	h.owner.dir = dir
	h.owner.mu.Unlock()
	reconnect("after")
	startsInFolder()
}
