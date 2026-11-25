package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const testRemoteProfileID = "D644173E-436D-4202-AC5B-12314CBD29E4"
const testRemoteInstallation = "11111111111111111111111111111111"
const testRemoteEpoch = "22222222222222222222222222222222"

func TestRemoteServersFileRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), "remote-servers.json")
	want := savedRemoteServer{"1E21EFD0-BB80-49F4-998A-C24B4CCE2179", testRemoteProfileID, "mini", testRemoteInstallation, "#2288AA"}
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
			info:       remoteServerProbe{remoteServerVersion{"mini", protocolVersion, "build", "mini"}, installation, testRemoteEpoch},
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
		resp := call(owner, "servers.list", "{}")
		var result struct {
			Local        remoteServerVersion
			ColorPalette []string
			Servers      []remoteServerRow
		}
		if resp.Error != nil || json.Unmarshal(resp.Result, &result) != nil || result.Servers == nil {
			t.Fatalf("list: %+v", resp)
		}
		if result.Local.DeviceKind == "" || len(result.ColorPalette) != len(remoteServerPalette) {
			t.Fatalf("list omitted local device kind or palette: %s", resp.Result)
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
	for _, method := range []string{"servers.add", "servers.retry", "servers.remove", "servers.setColor", "servers.rename"} {
		denied := call(peer, method, addPayload)
		if denied.Error == nil || denied.Error.Code != "local_owner_required" {
			t.Fatalf("unauthorized %s: %+v", method, denied)
		}
	}
	invalid := call(owner, "servers.list", "null")
	if invalid.Error == nil || invalid.Error.Code != "invalid_request" {
		t.Fatalf("accepted non-object payload: %+v", invalid)
	}
	info := call(owner, "server.info", "{}")
	var capabilities hostInfo
	if json.Unmarshal(info.Result, &capabilities) != nil || !slices.Contains(capabilities.Methods, "servers.rename") {
		t.Errorf("rename is not advertised: %s", info.Result)
	}

	added := call(owner, "servers.add", addPayload)
	wantOK(added)
	var row remoteServerRow
	if json.Unmarshal(added.Result, &row) != nil || row.Endpoint == nil || row.InstallationID != testRemoteInstallation ||
		row.Status != "connected" || row.DeviceKind != "mini" || row.Color != remoteServerPalette[0] || added.Revision <= before.Revision ||
		row.DisplayName != "mini" {
		t.Fatalf("add: %s", added.Result)
	}
	first := nextAttempt()
	repeated := call(owner, "servers.add", addPayload)
	if string(repeated.Result) != string(added.Result) {
		t.Fatalf("repeat add: %s", repeated.Result)
	}

	idPayload := `{"id":"` + row.ID + `"}`
	colorPayload := `{"id":"` + row.ID + `","color":"#ffffff"}`
	invalidColor := call(owner, "servers.setColor", `{"id":"`+row.ID+`","color":"#xyzabc"}`)
	if invalidColor.Error == nil || invalidColor.Error.Code != "invalid_request" {
		t.Fatalf("accepted invalid color: %+v", invalidColor)
	}
	changed := call(owner, "servers.setColor", colorPayload)
	wantOK(changed)
	if changed.Revision <= added.Revision || waitStatus("connected").Color != "#FFFFFF" {
		t.Fatalf("color was not published: %+v", changed)
	}
	renamePayload := fmt.Sprintf(`{"id":%q,"displayName":"  Studio Mac  "}`, row.ID)
	renamed := call(owner, "servers.rename", renamePayload)
	wantOK(renamed)
	if renamed.Revision <= changed.Revision || waitStatus("connected").DisplayName != "Studio Mac" {
		t.Fatalf("name was not published: %+v", renamed)
	}
	unchanged := call(owner, "servers.rename", renamePayload)
	wantOK(unchanged)
	if unchanged.Revision != renamed.Revision {
		t.Fatalf("repeating rename invalidated the list: %+v", unchanged)
	}
	for _, name := range []string{`"  "`, `"` + strings.Repeat("é", 128) + `"`, "\"\xff\""} {
		invalid := call(owner, "servers.rename", fmt.Sprintf(`{"id":%q,"displayName":%s}`, row.ID, name))
		if invalid.Error == nil || invalid.Error.Code != "invalid_request" {
			t.Errorf("accepted invalid rename %q: %+v", name, invalid)
		}
	}
	missing := call(owner, "servers.rename", fmt.Sprintf(`{"id":%q,"displayName":"Missing"}`, testRemoteProfileID))
	if missing.Error == nil || missing.Error.Code != "registry_unavailable" {
		t.Errorf("unexpected rename for unknown server: %+v", missing)
	}
	peerListing := call(peer, "servers.list", "{}")
	wantOK(peerListing)
	var peerResult struct {
		Servers      []remoteServerRow
		ColorPalette []string
	}
	if json.Unmarshal(peerListing.Result, &peerResult) != nil || len(peerResult.Servers) != 1 ||
		peerResult.Servers[0].Color != "" || peerResult.ColorPalette != nil {
		t.Fatalf("peer could read local colors: %s", peerListing.Result)
	}

	close(first.exited)
	offline := waitStatus("offline")
	if offline.Endpoint != nil || offline.Reason == nil || offline.Reason.Code != "connection_lost" ||
		offline.Color != "#FFFFFF" || offline.DisplayName != "Studio Mac" {
		t.Fatalf("offline: %+v", offline)
	}
	second := nextAttempt()
	if reconnected := waitStatus("connected"); reconnected.Color != "#FFFFFF" || reconnected.DisplayName != "Studio Mac" {
		t.Fatalf("server preferences lost on reconnect: %+v", reconnected)
	}

	registry.close()
	<-second.closed
	registry = newRemoteServers(dir, h.identity.ServerID, h.invalidate, profileReader, connect)
	h.remoteServers = registry
	t.Cleanup(registry.close)
	third := nextAttempt()
	if restarted := waitStatus("connected"); restarted.ID != row.ID || restarted.InstallationID != row.InstallationID ||
		restarted.Color != "#FFFFFF" || restarted.DisplayName != "Studio Mac" {
		t.Fatalf("pin changed after reload: %+v", restarted)
	}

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

	for _, name := range []string{`"` + strings.Repeat("é", 128) + `"`, "\"\xff\""} {
		invalid := call(owner, "servers.add", fmt.Sprintf(`{"profileID":%q,"displayName":%s}`, testRemoteProfileID, name))
		if invalid.Error == nil || invalid.Error.Code != "invalid_request" {
			t.Fatalf("accepted invalid add name %q: %+v", name, invalid)
		}
	}
	for _, test := range []struct{ input, want string }{{"  Desk Mac  ", "Desk Mac"}, {"  ", "mini"}} {
		added := call(owner, "servers.add", fmt.Sprintf(`{"profileID":%q,"displayName":%q}`, testRemoteProfileID, test.input))
		wantOK(added)
		var row remoteServerRow
		if json.Unmarshal(added.Result, &row) != nil || row.DisplayName != test.want {
			t.Fatalf("add with name %q: %s", test.input, added.Result)
		}
		attempt := nextAttempt()
		wantOK(call(owner, "servers.remove", fmt.Sprintf(`{"id":%q}`, row.ID)))
		<-attempt.closed
	}
}

func TestRemoteServersVersionMismatchDoesNotPublishEndpoint(t *testing.T) {
	for _, fixture := range remoteVersionFixtures {
		t.Run(fixture.name, func(t *testing.T) {
			fake, _, versions := fakeRemoteSSH(t, "")
			setVersions := func(terminal, host int) {
				t.Helper()
				if err := os.WriteFile(versions, fmt.Appendf(nil, "%d %d", terminal, host), 0600); err != nil {
					t.Fatal(err)
				}
			}
			setVersions(fixture.terminal, fixture.host)

			dir := t.TempDir()
			h, err := newHostServices(dir, "local-epoch")
			if err != nil {
				t.Fatal(err)
			}
			attemptStarted := make(chan struct{})
			proceed := make(chan struct{})
			var holdRetry atomic.Bool
			registryPath := filepath.Join(dir, "remote-servers.json")
			start := func() *remoteServers {
				registry := newRemoteServers(dir, h.identity.ServerID, h.invalidate,
					func(_ context.Context, id string) (sshProfile, string) {
						return sshProfile{ID: id, DisplayName: "Mini", Address: "mini.test"}, ""
					},
					func(ctx context.Context, profile sshProfile) (*remoteServerLink, remoteServerFailure) {
						if holdRetry.Load() {
							close(attemptStarted)
							select {
							case <-proceed:
							case <-ctx.Done():
								return nil, remoteServerFailure{"connection_lost", "connect"}
							}
						}
						return connectRemoteSSH(ctx, fake, defaultRemoteServerSocket, profile)
					})
				t.Cleanup(registry.close)
				h.remoteServers = registry
				return registry
			}
			ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
			defer cancel()
			owner := context.WithValue(ctx, hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
			call := func(method, payload string) hostResponse {
				return h.execute(owner, hostRequest{
					Version: hostProtocolVersion, ID: "test", Identity: &h.identity,
					Method: method, Payload: json.RawMessage(payload),
				})
			}
			registry := start()
			add := call("servers.add", `{"profileID":"`+testRemoteProfileID+`"}`)
			if add.Error == nil || add.Error.Code != fixture.code || add.Error.Phase != "checkVersion" || add.Result != nil {
				t.Fatalf("Add mismatch returned %+v", add)
			}
			if rows, code := registry.list(); code != "" || len(rows) != 0 {
				t.Fatalf("Add exposed rows: %+v, %q", rows, code)
			}
			if _, err := os.Stat(registryPath); !os.IsNotExist(err) {
				t.Fatalf("Add created registry state: %v", err)
			}
			registry.close()

			pin := savedRemoteServer{"1E21EFD0-BB80-49F4-998A-C24B4CCE2179", testRemoteProfileID, "Mini", testRemoteInstallation, ""}
			if err := saveRemoteServers(registryPath, []savedRemoteServer{pin}); err != nil {
				t.Fatal(err)
			}
			registry = start()
			wait := func(status string) remoteServerRow {
				t.Helper()
				for {
					listing := call("servers.list", "{}")
					var result struct{ Servers []remoteServerRow }
					if listing.Error != nil || json.Unmarshal(listing.Result, &result) != nil || len(result.Servers) != 1 {
						t.Fatalf("unexpected listing: %+v", listing)
					}
					if row := result.Servers[0]; row.Status == status {
						return row
					}
					if changed := call("changes.wait", fmt.Sprintf(`{"after":%d}`, listing.Revision)); changed.Error != nil {
						t.Fatal(changed.Error)
					}
				}
			}
			assertMismatch := func(row remoteServerRow) {
				t.Helper()
				if row.Endpoint != nil || row.Reason == nil || row.Reason.Code != fixture.code || row.savedRemoteServer != pin {
					t.Fatalf("unexpected mismatch row: %+v", row)
				}
			}
			assertMismatch(wait("offline"))

			holdRetry.Store(true)
			// The automatic attempt retains the mismatch and does not expose the old endpoint.
			select {
			case <-attemptStarted:
			case <-ctx.Done():
				t.Fatal(ctx.Err())
			}
			assertMismatch(wait("connecting"))
			holdRetry.Store(false)
			close(proceed)
			assertMismatch(wait("offline"))
			setVersions(protocolVersion, hostProtocolVersion)
			if result := call("servers.retry", `{"id":"`+pin.ID+`"}`); result.Error != nil {
				t.Fatal(result.Error)
			}
			reconnected := wait("connected")
			pin.Color = remoteServerPalette[0]
			if reconnected.Endpoint == nil || reconnected.Endpoint.Epoch != testRemoteEpoch ||
				reconnected.Reason != nil || reconnected.savedRemoteServer != pin {
				t.Fatalf("Retry did not reconnect to the matching pin: %+v", reconnected)
			}
		})
	}
}
