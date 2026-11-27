package main

import (
	"bytes"
	"context"
	"encoding/json"
	"testing"
)

func TestSSHConnectReceiptSurvivesLostReplyWithoutDuplicateProcess(t *testing.T) {
	h := nativeSSHHost(t)
	s := testServer(t)
	s.host, h.owner = h, s
	// OpenSSH stays in its handshake on a local proxy. No remote host is used.
	proxy := "exec /bin/sleep 60"
	draft := sshProfileDraft{DisplayName: "owned connection", Address: "example.invalid", sshProfileOptions: sshProfileOptions{ProxyCommand: &proxy}}
	profilePayload, _ := json.Marshal(sshProfileMutation{Draft: &draft})
	result, code := h.executeSSHProfiles(context.Background(), "ssh.profiles.create", profilePayload)
	if code != "" {
		t.Fatal(code)
	}
	profile := result.(sshProfileMutationResult).Profile
	if profile == nil {
		t.Fatal(result)
	}
	payload, _ := json.Marshal(map[string]any{"profileID": profile.ID, "expectedRevision": profile.Revision})
	id := sshExchangeStage(t, h, "ssh.connect", payload)
	operationPayload, _ := json.Marshal(map[string]string{"operationID": id})
	func() {
		// Hold the owner before its profile read so it cannot write the ledger yet.
		db, err := openHostDatabase(h.storage.databasePath, "rw")
		if err != nil {
			t.Fatal(err)
		}
		defer db.Close()
		if _, err := db.Exec("BEGIN EXCLUSIVE"); err != nil {
			t.Fatal(err)
		}
		defer db.Exec("ROLLBACK")
		submit, _ := json.Marshal(sshExchangeRequest{ID: id})
		ctx, cancel := context.WithCancel(context.Background())
		cancel()
		reply := h.execute(ctx, hostRequest{Version: 1, ID: "lost", Identity: &h.identity, Method: "ssh.exchange.submit", Payload: submit})
		if reply.Error == nil || reply.Error.Code != "cancelled" {
			t.Fatal(reply.Error)
		}
		if _, code := h.executeSSHConnections(context.Background(), "ssh.connections.operation", operationPayload); code != "missing_connection" {
			t.Fatalf("pending connect ledger lookup: %q", code)
		}
		status := sshExchangeCall(t, h, "status", sshExchangeRequest{ID: id})
		var receipt sshExchangeReceipt
		if status.Error != nil || json.Unmarshal(status.Result, &receipt) != nil || receipt.State != "running" {
			t.Fatalf("pending connect receipt: %s, %v", status.Result, status.Error)
		}
	}()
	data, _ := sshExchangeResult(t, h, id)
	var accepted sshConnectionSnapshot
	if err := json.Unmarshal(data, &accepted); err != nil {
		t.Fatal(err)
	}
	if accepted.Resource.OperationID != id || accepted.State != sshAccepted || accepted.Resource.ProfileRevision != profile.Revision || accepted.Resource.Owner != h.identity {
		t.Fatal(accepted)
	}
	ref := managedTerminalReference{accepted.Resource.ConnectionID, accepted.Resource.Generation}
	waitSSHState(t, h, ref, sshAuthenticating)
	if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: id}); reply.Error != nil {
		t.Fatal(reply.Error)
	}
	again, _ := sshExchangeResult(t, h, id)
	if !bytes.Equal(data, again) {
		t.Fatal("receipt changed or replayed")
	}
	s.mu.Lock()
	count, terminals := len(s.sshConnections), len(s.terminals)
	s.mu.Unlock()
	if count != 1 || terminals != 1 {
		t.Fatal("duplicate owned resource", count, terminals)
	}
	h.sshExchanges.expire(id)
	resolved, resolvedCode := h.executeSSHConnections(context.Background(), "ssh.connections.operation", operationPayload)
	if resolvedCode != "" || resolved.(sshConnectionSnapshot).Resource != accepted.Resource {
		t.Fatal("expired receipt lost accepted resource", resolvedCode)
	}
	replacement := &server{dir: s.dir, terminals: map[string]*terminal{}}
	if err := replacement.loadLedger(); err != nil {
		t.Fatal(err)
	}
	restoredHost := &hostServices{owner: replacement}
	restored, restoredCode := restoredHost.executeSSHConnections(context.Background(), "ssh.connections.operation", operationPayload)
	if restoredCode != "" || restored.(sshConnectionSnapshot).Resource != accepted.Resource || restored.(sshConnectionSnapshot).State != sshLost {
		t.Fatal("restart lost operation association", restoredCode)
	}
	// The stored launch snapshot remains revision 1 after a profile edit.
	draft.Address = "changed.invalid"
	update, _ := json.Marshal(sshProfileMutation{ID: profile.ID, ExpectedRevision: profile.Revision, Draft: &draft})
	if _, code := h.executeSSHProfiles(context.Background(), "ssh.profiles.update", update); code != "" {
		t.Fatal(code)
	}
	s.mu.Lock()
	address := s.sshConnections[ref.ConnectionID].profile.Address
	s.mu.Unlock()
	if address != "example.invalid" {
		t.Fatal("live launch snapshot changed")
	}
	if _, code := h.connectSSH(context.Background(), payload); code != "stale_revision" {
		t.Fatal("stale profile launched", code)
	}
	disconnect, _ := json.Marshal(ref)
	disconnectID := sshExchangeStage(t, h, "ssh.disconnect", disconnect)
	if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: disconnectID}); reply.Error != nil {
		t.Fatal(reply.Error)
	}
	sshExchangeResult(t, h, disconnectID)
	waitSSHState(t, h, ref, sshDisconnected)
	if reply := sshExchangeCall(t, h, "release", sshExchangeRequest{ID: id}); reply.Error == nil || reply.Error.Code != "missing_operation" {
		t.Fatal("expired receipt must remain absent", reply.Error)
	}
	if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: id}); reply.Error == nil || reply.Error.Code != "missing_operation" {
		t.Fatal("released receipt recreated connection", reply.Error)
	}
}

func TestSSHConnectRejectsViewerExecutableAndEnvironment(t *testing.T) {
	h := &hostServices{owner: &server{}}
	for _, payload := range []string{
		`{"profileID":"11111111-2222-3333-4444-555555555555","expectedRevision":1,"environment":{"SSH_AUTH_SOCK":"viewer"}}`,
		`{"profileID":"11111111-2222-3333-4444-555555555555","expectedRevision":1,"command":{"executable":"/bin/sh"}}`,
		`{"profileID":"11111111-2222-3333-4444-555555555555","expectedRevision":0}`,
	} {
		if _, code := h.connectSSH(context.Background(), json.RawMessage(payload)); code != "invalid_request" {
			t.Fatal(code)
		}
	}
}

func TestSSHDisconnectAcceptedResourcePreventsLaunch(t *testing.T) {
	s := testServer(t)
	h := &hostServices{owner: s, changed: make(chan struct{})}
	s.host = h
	snapshot := testSSHConnectionSnapshot()
	snapshot.State = sshAccepted
	c := &sshConnection{snapshot: snapshot}
	s.sshConnections = map[string]*sshConnection{snapshot.Resource.ConnectionID: c}
	s.managedLedger = map[string]*sshConnectionSnapshot{snapshot.Resource.TerminalID: snapshot}
	if err := s.remember(snapshot.Resource.TerminalID); err != nil {
		t.Fatal(err)
	}
	ref := managedTerminalReference{snapshot.Resource.ConnectionID, snapshot.Resource.Generation}
	if _, code := sshConnectionRequest(t, h, "ssh.disconnect", ref); code != "" {
		t.Fatal(code)
	}
	s.launchSSHConnection(c, 80, 24)
	if len(s.terminals) != 0 || snapshot.State != sshDisconnected {
		t.Fatal("cancelled accepted launch spawned")
	}
}

func TestSSHConnectionsListReturnsUnclosedReferences(t *testing.T) {
	if _, code := (&hostServices{}).executeSSHConnections(context.Background(), "ssh.connections.list", json.RawMessage(`{}`)); code != "unavailable" {
		t.Fatal(code)
	}
	s := testServer(t)
	h := &hostServices{owner: s, changed: make(chan struct{})}
	open := testSSHConnectionSnapshot()
	closed := testSSHConnectionSnapshot()
	closed.Resource.ConnectionID, closed.Resource.TerminalID, closed.Closed = "44444444-2222-3333-4444-555555555555", "ssh-closed", true
	s.sshConnections = map[string]*sshConnection{
		open.Resource.ConnectionID:   {snapshot: open},
		closed.Resource.ConnectionID: {snapshot: closed},
	}
	result, code := h.executeSSHConnections(context.Background(), "ssh.connections.list", json.RawMessage(`{}`))
	if code != "" {
		t.Fatal(code)
	}
	list := result.(sshConnectionList).Connections
	if len(list) != 1 || list[0].Resource != open.Resource || list[0].State != sshAuthenticating {
		t.Fatalf("%+v", list)
	}
	// The listed reference is sufficient for the generation-checked read.
	ref := managedTerminalReference{list[0].Resource.ConnectionID, list[0].Resource.Generation}
	if _, code := sshConnectionRequest(t, h, "ssh.connections.read", ref); code != "" {
		t.Fatal(code)
	}
}
