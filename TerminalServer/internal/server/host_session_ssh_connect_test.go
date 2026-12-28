package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

// sshConnectHost is a session host with an owner and one saved profile that
// connects through a local proxy, so no remote host is used.
func sshConnectHost(t *testing.T) (*hostServices, sshprofile.Profile) {
	t.Helper()
	h := paneCreateHost(t, true)
	proxy := "exec /bin/sleep 60"
	draft := sshprofile.Draft{DisplayName: "owned connection", Address: "example.invalid", Options: sshprofile.Options{ProxyCommand: &proxy}}
	payload, _ := json.Marshal(sshprofile.Mutation{Draft: &draft})
	result, code := h.executeSSHProfiles(context.Background(), "ssh.profiles.create", payload)
	if code != "" {
		t.Fatal(code)
	}
	profile := result.(sshprofile.MutationResult).Profile
	if profile == nil {
		t.Fatal(result)
	}
	return h, *profile
}

func sshConnectArguments(profileID string, revision uint64) string {
	data, _ := json.Marshal(sshConnectProfileArguments{WorkspaceTabID: "t1", SourcePaneID: "p1", Placement: "sameSlot", ProfileID: profileID, ExpectedRevision: revision})
	return string(data)
}

func sshConnectionCount(h *hostServices) int {
	h.owner.mu.Lock()
	defer h.owner.mu.Unlock()
	return len(h.owner.sshConnections)
}

// assertSSHProfilesChanged fails unless a launch moved the sshProfiles domain past cursor.
func assertSSHProfilesChanged(t *testing.T, h *hostServices, cursor uint64) {
	t.Helper()
	if _, _, relevant := h.changeWaitState(cursor, []hostapi.Domain{hostapi.DomainSSHProfiles}); !relevant {
		t.Fatal("the launch did not publish an sshProfiles change")
	}
}

func TestSSHConnectProfileCreatesRowAndConnection(t *testing.T) {
	t.Parallel()
	h, profile := sshConnectHost(t)
	pinSessionIDs(t, h, "N1")
	counter := h.sessionCounter
	cursor, _, _ := h.changeWaitState(0, nil)

	reply, code := runCommand(h, "c1", "ssh.connect_profile", sshConnectArguments(profile.ID, profile.Revision))
	if code != "" {
		t.Fatal(code)
	}
	if reply.Created["paneID"] != "N1" || reply.Created["outcome"] != "created" {
		t.Fatalf("created = %v", reply.Created)
	}
	assertSSHProfilesChanged(t, h, cursor)
	row := paneRowByID(t, h, "N1")
	var payload struct {
		GeneratedTitle string `json:"generatedTitle"`
		Context        struct {
			Label    string `json:"resolvedDisplayLabel"`
			Intent   string `json:"startupIntent"`
			Identity struct {
				ProfileID string `json:"profileID"`
				Revision  uint64 `json:"profileRevision"`
			} `json:"launchIdentity"`
		} `json:"sshTerminalContext"`
	}
	if err := json.Unmarshal([]byte(row.Payload), &payload); err != nil {
		t.Fatal(err)
	}
	if row.Kind != "sshTerminal" || payload.GeneratedTitle != "ssh owned connection" || payload.Context.Label != "owned connection" ||
		payload.Context.Intent != "ssh_session" || payload.Context.Identity.ProfileID != profile.ID || payload.Context.Identity.Revision != profile.Revision {
		t.Fatalf("row = %s", row.Payload)
	}
	layout := storedLayout(t, h, "t1")
	if slot := layout.SlotHolding("N1"); slot == nil || slot.ID != "s1" || reply.Created["slotID"] != "s1" {
		t.Fatalf("slot = %v, created = %v", slot, reply.Created)
	}
	if batch := lastBatch(t, h, counter); len(batch.Upserts.PaneTabs) == 0 || batch.Upserts.PaneTabs[0].ID != "N1" {
		t.Fatalf("batch = %+v", batch)
	}

	resource := sshPaneResource(row.Payload)
	if resource == nil {
		t.Fatalf("no serverResource in %s", row.Payload)
	}
	h.owner.mu.Lock()
	connection := h.owner.sshConnections[resource.ConnectionID]
	h.owner.mu.Unlock()
	if connection == nil || connection.snapshot.PaneID != "N1" || connection.snapshot.Resource != *resource || resource.TerminalID != "ssh-"+resource.ConnectionID ||
		resource.ProfileID != profile.ID || resource.ProfileRevision != profile.Revision {
		t.Fatalf("connection = %+v, resource = %+v", connection, resource)
	}
	var attempt sql.NullFloat64
	if err := h.storage.WithDatabase(context.Background(), func(db *sql.DB) error {
		return db.QueryRow("SELECT last_launch_attempt_at FROM ssh_profiles WHERE id = ?", profile.ID).Scan(&attempt)
	}); err != nil || !attempt.Valid {
		t.Fatalf("last_launch_attempt_at = %v, %v", attempt, err)
	}
}

func TestSSHConnectProfileRefusesStaleRevision(t *testing.T) {
	t.Parallel()
	h, profile := sshConnectHost(t)
	counter, panes := h.sessionCounter, len(sessionRead(t, h).Snapshot.PaneTabs)

	if _, code := runCommand(h, "c1", "ssh.connect_profile", sshConnectArguments(profile.ID, profile.Revision+1)); code != "stale_revision" {
		t.Fatalf("code = %q", code)
	}
	assertSSHConnectWroteNothing(t, h, counter, panes)
}

func TestSSHConnectProfileRefusesMissingAndInvalidProfile(t *testing.T) {
	t.Parallel()
	h, profile := sshConnectHost(t)
	counter, panes := h.sessionCounter, len(sessionRead(t, h).Snapshot.PaneTabs)

	if _, code := runCommand(h, "missing", "ssh.connect_profile", sshConnectArguments("11111111-2222-3333-4444-555555555555", 0)); code != "profile_not_found" {
		t.Fatalf("missing: %q", code)
	}
	sessionSQL(t, h, "UPDATE ssh_profiles SET address = '-x' WHERE id = ?", profile.ID)
	if _, code := runCommand(h, "invalid", "ssh.connect_profile", sshConnectArguments(profile.ID, 0)); code != "invalid_profile" {
		t.Fatalf("invalid: %q", code)
	}
	assertSSHConnectWroteNothing(t, h, counter, panes)
}

func assertSSHConnectWroteNothing(t *testing.T, h *hostServices, counter uint64, panes int) {
	t.Helper()
	if got := len(sessionRead(t, h).Snapshot.PaneTabs); got != panes {
		t.Fatalf("pane rows = %d, want %d", got, panes)
	}
	if n := sshConnectionCount(h); n != 0 {
		t.Fatalf("connections = %d", n)
	}
	if batches, err := h.sessionBatchesAfter(counter); err != nil || len(batches) != 0 {
		t.Fatalf("batches = %d, %v", len(batches), err)
	}
}

func TestSSHConnectProfileConnectionStartFailureKeepsPane(t *testing.T) {
	t.Parallel()
	h, profile := sshConnectHost(t)
	pinSessionIDs(t, h, "N1")
	// remember writes the ledger into a directory that does not exist.
	h.owner.mu.Lock()
	h.owner.dir = filepath.Join(t.TempDir(), "missing")
	h.owner.mu.Unlock()

	if _, code := runCommand(h, "c1", "ssh.connect_profile", sshConnectArguments(profile.ID, profile.Revision)); code != "" {
		t.Fatal(code)
	}
	if row := paneRowByID(t, h, "N1"); row.Kind != "sshTerminal" {
		t.Fatalf("row = %+v", row)
	}
	// The row said accepted; it shows the failure so the pane's reconnect applies.
	sshRowPass(t, h)
	assertRowState(t, h, "N1", sshFailed, "state_persistence_failed")
}

func TestSSHConnectProfileRetryStartsOnce(t *testing.T) {
	t.Parallel()
	h, profile := sshConnectHost(t)
	pinSessionIDs(t, h, "N1")
	arguments := sshConnectArguments(profile.ID, profile.Revision)

	first, code := runCommand(h, "c1", "ssh.connect_profile", arguments)
	if code != "" {
		t.Fatal(code)
	}
	counter := h.sessionCounter
	again, code := runCommand(h, "c1", "ssh.connect_profile", arguments)
	if code != "" || again.Created["paneID"] != first.Created["paneID"] || again.Sequence != first.Sequence {
		t.Fatalf("retry = %+v, %q", again, code)
	}
	if n := sshConnectionCount(h); n != 1 {
		t.Fatalf("connections = %d", n)
	}
	if h.sessionCounter != counter {
		t.Fatal("retry recorded a batch")
	}
}

func TestSSHConnectProfileRowHoldsNoSecret(t *testing.T) {
	h, profile := sshConnectHost(t)
	pinSessionIDs(t, h, "N1")
	const credential = "AAAAAAAA-1111-2222-3333-444444444444"
	counter := h.sessionCounter
	sessionSQL(t, h, "INSERT INTO ssh_credentials (id, created_at, updated_at) VALUES (?, 1, 1)", credential)
	sessionSQL(t, h, "INSERT INTO ssh_profile_credential_links (profile_id, purpose, credential_id) VALUES (?, 'login_password', ?)", profile.ID, credential)

	var logs bytes.Buffer
	log.SetOutput(&logs)
	t.Cleanup(func() { log.SetOutput(os.Stderr) })

	reply, code := runCommand(h, "c1", "ssh.connect_profile", sshConnectArguments(profile.ID, profile.Revision))
	if code != "" {
		t.Fatal(code)
	}
	receipt, _ := json.Marshal(reply)
	// Free text a connection could hold: it must reach no row, batch or log.
	const sentinel = "SENTINEL-prompt-and-stderr"
	c := waitConnectionState(t, h, "N1", sshAuthenticating)
	changeSSHConnection(h, c, func(s *sshConnectionSnapshot) {
		s.Helper = &sshHelperSnapshot{State: "unavailable", Diagnostic: sentinel}
		s.State, s.Error = sshFailed, sentinel
	})
	sshRowPass(t, h)
	_, connection := rowConnection(t, h, "N1")
	if connection == nil || connection.State != sshFailed || connection.Error != "" {
		t.Fatalf("connection = %+v", connection)
	}
	batches, err := h.sessionBatchesAfter(counter)
	if err != nil {
		t.Fatal(err)
	}
	batch, _ := json.Marshal(batches)
	for name, text := range map[string]string{"row": paneRowByID(t, h, "N1").Payload, "receipt": string(receipt), "batch": string(batch), "log": logs.String()} {
		if strings.Contains(strings.ToLower(text), strings.ToLower(credential)) || strings.Contains(text, "credentialLinks") || strings.Contains(text, sentinel) {
			t.Fatalf("%s holds a secret: %s", name, text)
		}
	}

	// Reconnecting the failed pane must also keep secrets out of row, receipt, batch, and log.
	reconnectCounter := h.sessionCounter
	generation := c.snapshot.Resource.Generation
	reconnectReply, code := runCommand(h, "r1", "ssh.reconnect", sshReconnectArgumentsJSON("N1", &generation))
	if code != "" {
		t.Fatal(code)
	}
	reconnectReceipt, _ := json.Marshal(reconnectReply)
	reconnectBatches, err := h.sessionBatchesAfter(reconnectCounter)
	if err != nil {
		t.Fatal(err)
	}
	reconnectBatch, _ := json.Marshal(reconnectBatches)
	for name, text := range map[string]string{"reconnect row": paneRowByID(t, h, "N1").Payload, "reconnect receipt": string(reconnectReceipt), "reconnect batch": string(reconnectBatch), "log": logs.String()} {
		if strings.Contains(strings.ToLower(text), strings.ToLower(credential)) || strings.Contains(text, "credentialLinks") || strings.Contains(text, sentinel) {
			t.Fatalf("%s holds a secret: %s", name, text)
		}
	}
}

func sshConnectFolderArguments(profileID, cwd string) string {
	data, _ := json.Marshal(sshConnectProfileArguments{WorkspaceTabID: "t1", SourcePaneID: "p1", Placement: "sameSlot", ProfileID: profileID, CWD: cwd})
	return string(data)
}

func TestSSHConnectProfileStartsInTheFolder(t *testing.T) {
	t.Parallel()
	h, profile := sshConnectHost(t)
	pinSessionIDs(t, h, "N1")

	if _, code := runCommand(h, "c1", "ssh.connect_profile", sshConnectFolderArguments(profile.ID, "/work/app feature")); code != "" {
		t.Fatal(code)
	}
	resource := sshPaneResource(paneRowByID(t, h, "N1").Payload)
	waitFor(t, "the launched command to change to the folder", func() bool {
		h.owner.mu.Lock()
		defer h.owner.mu.Unlock()
		terminal := h.owner.terminals[resource.TerminalID]
		return terminal != nil && strings.Contains(strings.Join(terminal.cmd.Args, " "), "/work/app feature")
	})
}

func TestSSHConnectProfileRefusesAFolderThatIsNotAnAbsolutePath(t *testing.T) {
	t.Parallel()
	h, profile := sshConnectHost(t)
	counter, panes := h.sessionCounter, len(sessionRead(t, h).Snapshot.PaneTabs)

	for i, cwd := range []string{"work", "-P", "/work/../x", "/work\nrm"} {
		if _, code := runCommand(h, fmt.Sprint("c", i), "ssh.connect_profile", sshConnectFolderArguments(profile.ID, cwd)); code != "invalid_location" {
			t.Fatalf("%q: code = %q", cwd, code)
		}
	}
	assertSSHConnectWroteNothing(t, h, counter, panes)
}

// A program without a folder of its own opens on the host of the SSH pane it was opened from.
func TestProgramFromAnSSHPane(t *testing.T) {
	t.Parallel()
	for operation, arguments := range map[string]func(source, program string) string{
		"pane.create": func(source, program string) string {
			return fmt.Sprintf(`{"workspaceTabID":"t1","sourcePaneID":%q,"placement":"sameSlot","kind":"terminal","program":%q}`, source, program)
		},
		"tab.create": func(source, program string) string {
			return fmt.Sprintf(`{"sourcePaneID":%q,"program":%q}`, source, program)
		},
	} {
		t.Run(operation, func(t *testing.T) {
			t.Parallel()
			h, profile := sshConnectHost(t)
			folder := t.TempDir()
			setTerminalPolicy(t, h, fmt.Sprintf(`{"version":1,"programs":[{"id":"here","name":"N","command":"run","openIn":"pane"},`+
				`{"id":"local","name":"N","command":"run","folder":%q,"openIn":"pane"}]}`, folder))
			create := func(id, operation, arguments string) sessionPaneTab {
				t.Helper()
				reply, code := runCommand(h, id, operation, arguments)
				if code != "" {
					t.Fatal(code)
				}
				return paneRowByID(t, h, reply.Created["paneID"])
			}
			source := create("c1", "ssh.connect_profile", sshConnectArguments(profile.ID, 0)).ID
			changeSSHConnection(h, waitConnectionState(t, h, source, sshAuthenticating), func(s *sshConnectionSnapshot) { s.Folder = "/srv/app" })

			local := create("c2", operation, arguments(source, "local"))
			if got := requestedCWD(t, h, local.ID); local.Kind != "terminal" || got != folder || sshConnectionCount(h) != 1 {
				t.Fatalf("a program with a folder: kind %q in %q, %d connections", local.Kind, got, sshConnectionCount(h))
			}

			remote := create("c3", operation, arguments(source, "here"))
			resource := sshPaneResource(remote.Payload)
			if remote.Kind != "sshTerminal" || resource == nil || resource.ProfileID != profile.ID ||
				!strings.Contains(remote.Payload, `"generatedTitle":"ssh owned connection"`) {
				t.Fatalf("row = %+v", remote)
			}
			waitFor(t, "the program to wait in the new session", func() bool {
				h.owner.mu.Lock()
				defer h.owner.mu.Unlock()
				term := h.owner.terminals[resource.TerminalID]
				if term == nil {
					return false
				}
				term.mu.Lock()
				defer term.mu.Unlock()
				return term.program != nil && term.program.command == "run"
			})
			h.owner.mu.Lock()
			connection := *h.owner.sshConnections[resource.ConnectionID].snapshot
			h.owner.mu.Unlock()
			if connection.PaneID != remote.ID || connection.Folder != "/srv/app" {
				t.Fatalf("connection = %+v", connection)
			}

			// A connection that cannot be registered leaves the program waiting until its pane goes.
			h.owner.mu.Lock()
			h.owner.dir = filepath.Join(t.TempDir(), "missing")
			h.owner.mu.Unlock()
			unstarted := create("c4", operation, arguments(source, "here"))
			if _, waiting := h.owner.pendingPrograms[unstarted.ID]; !waiting {
				t.Fatal("the program is not waiting for its terminal")
			}
			if _, code := runCommand(h, "c5", "pane.close", fmt.Sprintf(`{"paneID":%q}`, unstarted.ID)); code != "" {
				t.Fatal(code)
			}
			if _, waiting := h.owner.pendingPrograms[unstarted.ID]; waiting {
				t.Fatal("the closed pane's program is still waiting")
			}

			sessionSQL(t, h, "DELETE FROM ssh_profiles WHERE id = ?", profile.ID)
			before, connections, pending := sessionRead(t, h).Snapshot, sshConnectionCount(h), len(h.owner.pendingPrograms)
			if _, code := runCommand(h, "c6", operation, arguments(source, "here")); code != "profile_not_found" {
				t.Fatalf("deleted profile: %q", code)
			}
			if !reflect.DeepEqual(sessionRead(t, h).Snapshot, before) || sshConnectionCount(h) != connections || len(h.owner.pendingPrograms) != pending {
				t.Fatal("a refusal wrote")
			}
		})
	}
}
