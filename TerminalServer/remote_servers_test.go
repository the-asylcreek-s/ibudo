package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

const testRemoteProfileID = "D644173E-436D-4202-AC5B-12314CBD29E4"
const testRemoteInstallation = "11111111111111111111111111111111"
const testRemoteEpoch = "22222222222222222222222222222222"

func TestRemoteServersFileRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), "remote-servers.json")
	want := savedRemoteServer{"1E21EFD0-BB80-49F4-998A-C24B4CCE2179", testRemoteProfileID, "mini", testRemoteInstallation}
	if err := saveRemoteServers(path, []savedRemoteServer{want}); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(path)
	if err != nil || info.Mode().Perm() != 0600 {
		t.Fatalf("registry file permissions: %v, %v", info, err)
	}
	rows, err := loadRemoteServers(path, "local")
	if err != nil || len(rows) != 1 || rows[0] != want {
		t.Fatalf("load: %+v, %v", rows, err)
	}
	if _, err := loadRemoteServers(path, testRemoteInstallation); err == nil {
		t.Fatal("accepted a saved pin matching the local installation")
	}
}

func TestRemoteServersHostService(t *testing.T) {
	dir := t.TempDir()
	h, err := newHostServices(dir, "local-epoch")
	if err != nil {
		t.Fatal(err)
	}
	type attempt struct {
		exited chan struct{}
		closed chan struct{}
	}
	attempts := make(chan attempt, 5)
	var differentInstallation atomic.Bool
	connect := func(_ context.Context, _ sshProfile) (*remoteServerLink, remoteServerFailure) {
		a := attempt{make(chan struct{}), make(chan struct{})}
		attempts <- a
		installation := testRemoteInstallation
		if differentInstallation.Load() {
			installation = "33333333333333333333333333333333"
		}
		return &remoteServerLink{
			info:       remoteServerProbe{remoteServerVersion{"mini", protocolVersion, "build"}, installation, testRemoteEpoch},
			socketPath: "/tmp/fake/forward",
			exited:     a.exited,
			close:      func() { close(a.closed) },
		}, remoteServerFailure{}
	}
	profileReader := func(_ context.Context, id string) (sshProfile, string) {
		return sshProfile{ID: id, DisplayName: "Mini", Address: "mini.test"}, ""
	}
	registry := newRemoteServers(dir, h.identity.ServerID, h.invalidate, profileReader, connect)
	h.remoteServers = registry
	t.Cleanup(registry.close)
	peer := context.Background()
	owner := context.WithValue(peer, hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	call := func(ctx context.Context, method, payload string) hostResponse {
		return h.execute(ctx, hostRequest{Version: 1, ID: "fixture", Identity: &h.identity, Method: method, Payload: json.RawMessage(payload)})
	}
	list := func() (hostResponse, []remoteServerRow) {
		t.Helper()
		resp := call(peer, "servers.list", "{}")
		var result struct{ Servers []remoteServerRow }
		if resp.Error != nil || json.Unmarshal(resp.Result, &result) != nil || result.Servers == nil {
			t.Fatalf("list: %+v", resp)
		}
		return resp, result.Servers
	}
	wantOK := func(resp hostResponse) {
		t.Helper()
		if resp.Error != nil {
			t.Fatal(resp.Error)
		}
	}
	nextAttempt := func() attempt {
		t.Helper()
		select {
		case a := <-attempts:
			return a
		case <-time.After(5 * time.Second):
			t.Fatal("connection did not start")
			return attempt{}
		}
	}
	waitStatus := func(status string) remoteServerRow {
		t.Helper()
		timeout, cancel := context.WithTimeout(peer, 5*time.Second)
		defer cancel()
		for {
			before, rows := list()
			if len(rows) == 1 && rows[0].Status == status {
				return rows[0]
			}
			payload, _ := json.Marshal(map[string]uint64{"after": before.Revision})
			after := call(timeout, "changes.wait", string(payload))
			wantOK(after)
			if after.Revision <= before.Revision {
				t.Fatal("list did not wake on change")
			}
		}
	}

	before, empty := list()
	if len(empty) != 0 {
		t.Fatal(empty)
	}
	addPayload := `{"profileID":"` + testRemoteProfileID + `"}`
	for _, method := range []string{"servers.add", "servers.retry", "servers.remove"} {
		denied := call(peer, method, addPayload)
		if denied.Error == nil || denied.Error.Code != "local_owner_required" {
			t.Fatalf("unauthorized %s: %+v", method, denied)
		}
	}
	invalid := call(owner, "servers.list", "null")
	if invalid.Error == nil || invalid.Error.Code != "invalid_request" {
		t.Fatalf("accepted non-object payload: %+v", invalid)
	}

	added := call(owner, "servers.add", addPayload)
	wantOK(added)
	var row remoteServerRow
	if json.Unmarshal(added.Result, &row) != nil || row.Endpoint == nil || row.InstallationID != testRemoteInstallation ||
		row.Status != "connected" || added.Revision <= before.Revision {
		t.Fatalf("add: %s", added.Result)
	}
	first := nextAttempt()
	repeated := call(owner, "servers.add", addPayload)
	if string(repeated.Result) != string(added.Result) {
		t.Fatalf("repeat add: %s", repeated.Result)
	}

	close(first.exited)
	offline := waitStatus("offline")
	if offline.Endpoint != nil || offline.Reason == nil || offline.Reason.Code != "connection_lost" {
		t.Fatalf("offline: %+v", offline)
	}
	second := nextAttempt()
	waitStatus("connected")

	registry.close()
	<-second.closed
	registry = newRemoteServers(dir, h.identity.ServerID, h.invalidate, profileReader, connect)
	h.remoteServers = registry
	t.Cleanup(registry.close)
	third := nextAttempt()
	if restarted := waitStatus("connected"); restarted.ID != row.ID || restarted.InstallationID != row.InstallationID {
		t.Fatalf("pin changed after reload: %+v", restarted)
	}

	idPayload := `{"id":"` + row.ID + `"}`
	differentInstallation.Store(true)
	wantOK(call(owner, "servers.retry", idPayload))
	fourth := nextAttempt()
	<-third.closed
	<-fourth.closed
	mismatch := waitStatus("offline")
	if mismatch.Endpoint != nil || mismatch.Reason == nil || mismatch.Reason.Code != "identity_mismatch" ||
		mismatch.InstallationID != testRemoteInstallation {
		t.Fatalf("accepted a replacement installation: %+v", mismatch)
	}
	differentInstallation.Store(false)
	wantOK(call(owner, "servers.retry", idPayload))
	fifth := nextAttempt()
	waitStatus("connected")
	wantOK(call(owner, "servers.remove", idPayload))
	<-fifth.closed
	wantOK(call(owner, "servers.remove", idPayload))
	_, rows := list()
	if len(rows) != 0 {
		t.Fatal(rows)
	}
	saved, err := loadRemoteServers(registry.path, h.identity.ServerID)
	if err != nil || len(saved) != 0 {
		t.Fatalf("remove was not persisted: %+v, %v", saved, err)
	}
}
