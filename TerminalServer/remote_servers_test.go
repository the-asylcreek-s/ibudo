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

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

const testRemoteProfileID = "D644173E-436D-4202-AC5B-12314CBD29E4"
const testRemoteInstallation = "11111111111111111111111111111111"
const testRemoteEpoch = "22222222222222222222222222222222"

func TestRemoteServersFileRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), "remote-servers.json")
	want := savedRemoteServer{
		ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", ProfileID: testRemoteProfileID,
		DisplayName: "mini", InstallationID: testRemoteInstallation, Color: "#2288AA",
	}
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
	want.Disabled = true
	if err := saveRemoteServers(path, []savedRemoteServer{want}); err != nil {
		t.Fatal(err)
	}
	rows, err = loadRemoteServers(path, "local")
	if err != nil || len(rows) != 1 || rows[0] != want || !rows[0].Disabled {
		t.Fatalf("load disabled: %+v, %v", rows, err)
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
	connect := func(_ context.Context, _ sshprofile.Profile) (*remoteServerLink, remoteServerFailure) {
		a := attempt{make(chan struct{}), make(chan struct{})}
		attempts <- a
		installation := testRemoteInstallation
		if differentInstallation.Load() {
			installation = "33333333333333333333333333333333"
		}
		return &remoteServerLink{
			info:       remoteServerProbe{remoteServerVersion{"mini", hostapi.TerminalProtocolVersion, "build", "mini"}, installation, testRemoteEpoch},
			socketPath: "/tmp/fake/forward",
			exited:     a.exited,
			close:      func() { close(a.closed) },
		}, remoteServerFailure{}
	}
	profileReader := func(_ context.Context, id string) (sshprofile.Profile, string) {
		return sshprofile.Profile{ID: id, DisplayName: "Mini", Address: "mini.test"}, ""
	}
	registry := newRemoteServers(dir, h.identity.ServerID, h.invalidateRemoteServers, nil, profileReader, connect)
	h.remoteServers = registry
	t.Cleanup(registry.close)
	peer := context.Background()
	owner := context.WithValue(peer, hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	call := func(ctx context.Context, method, payload string) hostapi.Response {
		return h.execute(ctx, hostapi.Request{Version: 1, ID: "fixture", Identity: &h.identity, Method: method, Payload: json.RawMessage(payload)})
	}
	list := func() (hostapi.Response, []remoteServerRow) {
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
	wantOK := func(resp hostapi.Response) {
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
	var capabilities hostapi.Info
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
	registry = newRemoteServers(dir, h.identity.ServerID, h.invalidateRemoteServers, nil, profileReader, connect)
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
			t.Parallel()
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
				registry := newRemoteServers(dir, h.identity.ServerID, h.invalidateRemoteServers, nil,
					func(_ context.Context, id string) (sshprofile.Profile, string) {
						return sshprofile.Profile{ID: id, DisplayName: "Mini", Address: "mini.test"}, ""
					},
					func(ctx context.Context, profile sshprofile.Profile) (*remoteServerLink, remoteServerFailure) {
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
			call := func(method, payload string) hostapi.Response {
				return h.execute(owner, hostapi.Request{
					Version: hostapi.Version, ID: "test", Identity: &h.identity,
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

			pin := savedRemoteServer{
				ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", ProfileID: testRemoteProfileID,
				DisplayName: "Mini", InstallationID: testRemoteInstallation,
			}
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
			setVersions(hostapi.TerminalProtocolVersion, hostapi.Version)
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

func TestRemoteServersToggleEnabled(t *testing.T) {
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
	var connectCalls atomic.Int32
	connect := func(_ context.Context, _ sshprofile.Profile) (*remoteServerLink, remoteServerFailure) {
		connectCalls.Add(1)
		a := attempt{make(chan struct{}), make(chan struct{})}
		attempts <- a
		return &remoteServerLink{
			info:       remoteServerProbe{remoteServerVersion{"book", hostapi.TerminalProtocolVersion, "build", "laptop"}, testRemoteInstallation, testRemoteEpoch},
			socketPath: "/tmp/fake/book",
			exited:     a.exited,
			close:      func() { close(a.closed) },
		}, remoteServerFailure{}
	}
	profileReader := func(_ context.Context, id string) (sshprofile.Profile, string) {
		return sshprofile.Profile{ID: id, DisplayName: "Book", Address: "book.test"}, ""
	}
	startRegistry := func() *remoteServers {
		registry := newRemoteServers(dir, h.identity.ServerID, h.invalidateRemoteServers, nil, profileReader, connect)
		h.remoteServers = registry
		return registry
	}
	registry := startRegistry()
	defer func() { registry.close() }()

	peer := context.Background()
	owner := context.WithValue(peer, hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	call := func(ctx context.Context, method, payload string) hostapi.Response {
		return h.execute(ctx, hostapi.Request{Version: 1, ID: "toggle", Identity: &h.identity, Method: method, Payload: json.RawMessage(payload)})
	}
	list := func() (hostapi.Response, []remoteServerRow) {
		t.Helper()
		resp := call(owner, "servers.list", "{}")
		var result struct {
			Servers []remoteServerRow
		}
		if resp.Error != nil || json.Unmarshal(resp.Result, &result) != nil {
			t.Fatalf("list: %+v", resp)
		}
		return resp, result.Servers
	}
	wantOK := func(resp hostapi.Response) {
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
		}
	}

	info := call(owner, "server.info", "{}")
	var capabilities hostapi.Info
	if json.Unmarshal(info.Result, &capabilities) != nil || !slices.Contains(capabilities.Methods, "servers.setEnabled") {
		t.Fatalf("servers.setEnabled is not advertised: %s", info.Result)
	}
	if denied := call(peer, "servers.setEnabled", fmt.Sprintf(`{"id":%q,"enabled":false}`, testRemoteProfileID)); denied.Error == nil || denied.Error.Code != "local_owner_required" {
		t.Fatalf("unauthorized setEnabled: %+v", denied)
	}

	added := call(owner, "servers.add", fmt.Sprintf(`{"profileID":%q}`, testRemoteProfileID))
	wantOK(added)
	var row remoteServerRow
	if json.Unmarshal(added.Result, &row) != nil || row.Status != "connected" || row.Disabled {
		t.Fatalf("add: %s", added.Result)
	}
	first := nextAttempt()
	wantOK(call(owner, "servers.setColor", fmt.Sprintf(`{"id":%q,"color":"#0D9488"}`, row.ID)))
	wantOK(call(owner, "servers.rename", fmt.Sprintf(`{"id":%q,"displayName":"Book"}`, row.ID)))

	for _, bad := range []string{
		fmt.Sprintf(`{"id":%q}`, row.ID),
		`{"id":"not-a-uuid","enabled":false}`,
	} {
		invalid := call(owner, "servers.setEnabled", bad)
		if invalid.Error == nil || invalid.Error.Code != "invalid_request" {
			t.Fatalf("accepted invalid setEnabled %s: %+v", bad, invalid)
		}
	}
	if missing := call(owner, "servers.setEnabled", fmt.Sprintf(`{"id":%q,"enabled":false}`, testRemoteProfileID)); missing.Error == nil || missing.Error.Code != "registry_unavailable" {
		t.Fatalf("unexpected setEnabled for unknown server: %+v", missing)
	}

	beforeOff, _ := list()
	disabled := call(owner, "servers.setEnabled", fmt.Sprintf(`{"id":%q,"enabled":false}`, row.ID))
	wantOK(disabled)
	if disabled.Revision <= beforeOff.Revision {
		t.Fatalf("setEnabled(false) did not advance revision: %+v", disabled)
	}
	select {
	case <-first.closed:
	case <-time.After(5 * time.Second):
		t.Fatal("turning server off did not close the active forward")
	}

	_, rows := list()
	if len(rows) != 1 || rows[0].Status != "off" || !rows[0].Disabled || rows[0].Endpoint != nil || rows[0].Reason != nil ||
		rows[0].ID != row.ID || rows[0].InstallationID != row.InstallationID || rows[0].DisplayName != "Book" || rows[0].Color != "#0D9488" {
		t.Fatalf("off row mismatch: %+v", rows)
	}

	repeatOff := call(owner, "servers.setEnabled", fmt.Sprintf(`{"id":%q,"enabled":false}`, row.ID))
	wantOK(repeatOff)
	if repeatOff.Revision != disabled.Revision {
		t.Fatalf("repeating setEnabled(false) invalidated the list: %+v", repeatOff)
	}

	wantOK(call(owner, "servers.retry", fmt.Sprintf(`{"id":%q}`, row.ID)))
	wantOK(call(owner, "servers.rename", fmt.Sprintf(`{"id":%q,"displayName":"Work Book"}`, row.ID)))
	callsAfterOff := connectCalls.Load()

	// Reload from disk: must stay off and make zero connection attempts.
	registry.close()
	registry = startRegistry()
	time.Sleep(50 * time.Millisecond)
	if connectCalls.Load() != callsAfterOff {
		t.Fatalf("disabled server attempted connection after reload: %d -> %d", callsAfterOff, connectCalls.Load())
	}
	_, reloaded := list()
	if len(reloaded) != 1 || reloaded[0].Status != "off" || !reloaded[0].Disabled || reloaded[0].Endpoint != nil || reloaded[0].Reason != nil ||
		reloaded[0].ID != row.ID || reloaded[0].InstallationID != row.InstallationID || reloaded[0].DisplayName != "Work Book" || reloaded[0].Color != "#0D9488" {
		t.Fatalf("reloaded off row mismatch: %+v", reloaded)
	}

	// Turning back on reconnects with the same row ID and installation ID.
	enabled := call(owner, "servers.setEnabled", fmt.Sprintf(`{"id":%q,"enabled":true}`, row.ID))
	wantOK(enabled)
	second := nextAttempt()
	reconnected := waitStatus("connected")
	if reconnected.Disabled || reconnected.Endpoint == nil || reconnected.Reason != nil ||
		reconnected.ID != row.ID || reconnected.InstallationID != row.InstallationID ||
		reconnected.DisplayName != "Work Book" || reconnected.Color != "#0D9488" {
		t.Fatalf("reconnected row mismatch: %+v", reconnected)
	}
	afterOn, _ := list()
	repeatOn := call(owner, "servers.setEnabled", fmt.Sprintf(`{"id":%q,"enabled":true}`, row.ID))
	wantOK(repeatOn)
	if repeatOn.Revision != afterOn.Revision {
		t.Fatalf("repeating setEnabled(true) invalidated the list: %+v", repeatOn)
	}

	// Turn off again, reload, and remove while off (never started supervisor).
	wantOK(call(owner, "servers.setEnabled", fmt.Sprintf(`{"id":%q,"enabled":false}`, row.ID)))
	<-second.closed
	registry.close()
	registry = startRegistry()
	wantOK(call(owner, "servers.remove", fmt.Sprintf(`{"id":%q}`, row.ID)))
	_, empty := list()
	if len(empty) != 0 {
		t.Fatalf("expected empty list after removing off server: %+v", empty)
	}
}

func TestRemoteServersRapidToggleWaitsForPreviousForwardToClose(t *testing.T) {
	dir := t.TempDir()
	h, err := newHostServices(dir, "local-epoch")
	if err != nil {
		t.Fatal(err)
	}
	releaseFirstClose := make(chan struct{})
	firstClosing := make(chan struct{})
	secondStarted := make(chan struct{})
	var connectCalls atomic.Int32
	connect := func(_ context.Context, _ sshprofile.Profile) (*remoteServerLink, remoteServerFailure) {
		n := connectCalls.Add(1)
		if n == 2 {
			close(secondStarted)
		}
		return &remoteServerLink{
			info:       remoteServerProbe{remoteServerVersion{"book", hostapi.TerminalProtocolVersion, "build", "laptop"}, testRemoteInstallation, testRemoteEpoch},
			socketPath: "/tmp/fake/book",
			exited:     make(chan struct{}),
			close: func() {
				if n == 1 {
					close(firstClosing)
					<-releaseFirstClose
				}
			},
		}, remoteServerFailure{}
	}
	profileReader := func(_ context.Context, id string) (sshprofile.Profile, string) {
		return sshprofile.Profile{ID: id, DisplayName: "Book", Address: "book.test"}, ""
	}
	registry := newRemoteServers(dir, h.identity.ServerID, h.invalidateRemoteServers, nil, profileReader, connect)
	h.remoteServers = registry
	defer func() {
		select {
		case <-releaseFirstClose:
		default:
			close(releaseFirstClose)
		}
		registry.close()
	}()

	owner := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	call := func(method, payload string) hostapi.Response {
		return h.execute(owner, hostapi.Request{Version: 1, ID: "rapid", Identity: &h.identity, Method: method, Payload: json.RawMessage(payload)})
	}
	added := call("servers.add", fmt.Sprintf(`{"profileID":%q}`, testRemoteProfileID))
	if added.Error != nil {
		t.Fatal(added.Error)
	}
	var row remoteServerRow
	if err := json.Unmarshal(added.Result, &row); err != nil {
		t.Fatal(err)
	}

	firstOffDone := make(chan hostapi.Response, 1)
	go func() {
		firstOffDone <- call("servers.setEnabled", fmt.Sprintf(`{"id":%q,"enabled":false}`, row.ID))
	}()
	select {
	case <-firstClosing:
	case <-time.After(5 * time.Second):
		t.Fatal("first forward did not start closing")
	}

	// A duplicate Turn Off while teardown is still running must also wait for the forward to close.
	duplicateOffDone := make(chan hostapi.Response, 1)
	go func() {
		duplicateOffDone <- call("servers.setEnabled", fmt.Sprintf(`{"id":%q,"enabled":false}`, row.ID))
	}()
	select {
	case resp := <-duplicateOffDone:
		t.Fatalf("duplicate setEnabled(false) returned before forward finished closing: %+v", resp)
	case <-time.After(50 * time.Millisecond):
	}

	// Off -> On -> Off -> On while the original forward is still closing.
	if resp := call("servers.setEnabled", fmt.Sprintf(`{"id":%q,"enabled":true}`, row.ID)); resp.Error != nil {
		t.Fatal(resp.Error)
	}
	secondOffDone := make(chan hostapi.Response, 1)
	go func() {
		secondOffDone <- call("servers.setEnabled", fmt.Sprintf(`{"id":%q,"enabled":false}`, row.ID))
	}()
	// Wait until the intermediate Off has persisted Disabled=true before issuing the final On.
	deadline := time.Now().Add(5 * time.Second)
	for {
		rows, code := registry.list()
		if code == "" && len(rows) == 1 && rows[0].Disabled {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("intermediate setEnabled(false) did not take effect")
		}
		time.Sleep(5 * time.Millisecond)
	}
	if resp := call("servers.setEnabled", fmt.Sprintf(`{"id":%q,"enabled":true}`, row.ID)); resp.Error != nil {
		t.Fatal(resp.Error)
	}

	select {
	case <-secondStarted:
		t.Fatal("new SSH forward started before original forward finished closing")
	case <-time.After(100 * time.Millisecond):
	}
	if got := connectCalls.Load(); got != 1 {
		t.Fatalf("expected 1 connect call while first forward is still closing, got %d", got)
	}

	close(releaseFirstClose)
	if resp := <-firstOffDone; resp.Error != nil {
		t.Fatal(resp.Error)
	}
	if resp := <-duplicateOffDone; resp.Error != nil {
		t.Fatal(resp.Error)
	}
	if resp := <-secondOffDone; resp.Error != nil {
		t.Fatal(resp.Error)
	}
	select {
	case <-secondStarted:
	case <-time.After(5 * time.Second):
		t.Fatal("final On did not connect after original forward finished closing")
	}
}

func TestRemoteServersTurnOffAfterReconnectBudget(t *testing.T) {
	oldBudget := remoteReconnectBudget
	remoteReconnectBudget = 500 * time.Millisecond
	t.Cleanup(func() { remoteReconnectBudget = oldBudget })

	dir := t.TempDir()
	path := filepath.Join(dir, "remote-servers.json")
	pin := savedRemoteServer{
		ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", ProfileID: testRemoteProfileID,
		DisplayName: "Mini", InstallationID: testRemoteInstallation,
	}
	if err := saveRemoteServers(path, []savedRemoteServer{pin}); err != nil {
		t.Fatal(err)
	}
	var connectCalls atomic.Int32
	connect := func(context.Context, sshprofile.Profile) (*remoteServerLink, remoteServerFailure) {
		connectCalls.Add(1)
		return nil, remoteServerFailure{"connection_lost", "connect"}
	}
	events := make(chan activity.Event, 1)
	registry := newRemoteServers(dir, "local", func() uint64 { return 0 },
		func(event activity.Event) { events <- event },
		func(_ context.Context, id string) (sshprofile.Profile, string) {
			return sshprofile.Profile{ID: id, DisplayName: "Mini", Address: "mini.test"}, ""
		}, connect)
	t.Cleanup(registry.close)

	var event activity.Event
	select {
	case event = <-events:
	case <-time.After(5 * time.Second):
		t.Fatal("server did not give up")
	}
	if event.EventType != "remote_server.reconnect_gave_up" || event.Category != "ssh" || event.Status != "failed" ||
		event.DiagnosticCode != "reconnect_gave_up" || event.Context.ScopeID == nil || *event.Context.ScopeID != pin.ID ||
		event.Metadata["code"] != "connection_lost" {
		t.Fatalf("unexpected event: %+v", event)
	}
	// Backoff starts at one second, so the second failure exhausts the budget.
	if calls := connectCalls.Load(); calls != 2 {
		t.Fatalf("connect calls = %d, want 2", calls)
	}
	rows, code := registry.list()
	if code != "" || len(rows) != 1 || rows[0].Status != "off" || !rows[0].Disabled || rows[0].Reason != nil {
		t.Fatalf("row after giving up: %+v, %q", rows, code)
	}
	if saved, err := loadRemoteServers(path, "local"); err != nil || len(saved) != 1 || !saved[0].Disabled {
		t.Fatalf("saved after giving up: %+v, %v", saved, err)
	}

	if code := registry.setEnabled(pin.ID, true); code != "" {
		t.Fatal(code)
	}
	deadline := time.Now().Add(5 * time.Second)
	for connectCalls.Load() < 3 {
		if time.Now().After(deadline) {
			t.Fatal("turning the server on did not reconnect")
		}
		time.Sleep(10 * time.Millisecond)
	}
}
