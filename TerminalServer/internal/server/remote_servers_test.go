package server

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

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/remoteservers"
	"ibudo-terminal-server/internal/sshprofile"
)

func TestRemoteServersHostService(t *testing.T) {
	t.Parallel()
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
	connect := func(_ context.Context, _ sshprofile.Profile, _ string) (*remoteservers.Link, remoteservers.Failure) {
		a := attempt{make(chan struct{}), make(chan struct{})}
		attempts <- a
		installation := testRemoteInstallation
		if differentInstallation.Load() {
			installation = "33333333333333333333333333333333"
		}
		return &remoteservers.Link{
			Info:       remoteservers.Probe{Version: remoteservers.Version{Hostname: "mini", ProtocolVersion: hostapi.TerminalProtocolVersion, MinimumProtocolVersion: hostapi.MinimumTerminalProtocolVersion, Build: "build", DeviceKind: "mini"}, InstallationID: installation, Epoch: testRemoteEpoch},
			SocketPath: "/tmp/fake/forward",
			Exited:     a.exited,
			Close:      func() { close(a.closed) },
		}, remoteservers.Failure{}
	}
	profileReader := func(_ context.Context, id string) (sshprofile.Profile, string) {
		return sshprofile.Profile{ID: id, DisplayName: "Mini", Address: "mini.test"}, ""
	}
	registry := remoteservers.New(dir, h.peer(), h.invalidateRemoteServers, nil, profileReader, connect)
	h.remoteServers = registry
	t.Cleanup(registry.Close)
	peer := context.Background()
	owner := context.WithValue(peer, hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	call := func(ctx context.Context, method, payload string) hostapi.Response {
		return h.execute(ctx, hostapi.Request{Version: 1, ID: "fixture", Identity: &h.identity, Method: method, Payload: json.RawMessage(payload)})
	}
	list := func() (hostapi.Response, []remoteservers.Row) {
		t.Helper()
		resp := call(owner, "servers.list", "{}")
		var result struct {
			Local        remoteservers.Version
			ColorPalette []string
			Servers      []remoteservers.Row
		}
		if resp.Error != nil || json.Unmarshal(resp.Result, &result) != nil || result.Servers == nil {
			t.Fatalf("list: %+v", resp)
		}
		if result.Local.DeviceKind == "" || len(result.ColorPalette) != len(remoteservers.Palette) {
			t.Fatalf("list omitted local device kind or palette: %s", resp.Result)
		}
		if result.Local.ServerVersion != hostapi.ServerVersion {
			t.Fatalf("local server version = %q", result.Local.ServerVersion)
		}
		if result.Local.MinimumProtocolVersion != hostapi.MinimumTerminalProtocolVersion {
			t.Fatalf("list omitted the local minimum protocol version: %s", resp.Result)
		}
		for _, row := range result.Servers {
			if row.ProtocolVersion != 0 && row.MinimumProtocolVersion != hostapi.MinimumTerminalProtocolVersion {
				t.Fatalf("row omitted the minimum protocol version: %+v", row)
			}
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
	waitStatus := func(status string) remoteservers.Row {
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
	for _, method := range []string{"servers.add", "servers.retry", "servers.remove", "servers.setColor", "servers.rename", "servers.kick"} {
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
	if json.Unmarshal(info.Result, &capabilities) != nil || !slices.Contains(capabilities.Methods, "servers.rename") ||
		!slices.Contains(capabilities.Methods, "servers.kick") {
		t.Errorf("rename or kick is not advertised: %s", info.Result)
	}
	if kicked := call(owner, "servers.kick", "{}"); kicked.Error != nil {
		t.Fatalf("kick: %+v", kicked.Error)
	}
	if bad := call(owner, "servers.kick", `{"x":1}`); bad.Error == nil || bad.Error.Code != "invalid_request" {
		t.Fatalf("kick accepted an unknown field: %+v", bad)
	}

	added := call(owner, "servers.add", addPayload)
	wantOK(added)
	var row remoteservers.Row
	if json.Unmarshal(added.Result, &row) != nil || row.Endpoint == nil || row.InstallationID != testRemoteInstallation ||
		row.Status != "connected" || row.DeviceKind != "mini" || row.Color != remoteservers.Palette[0] || added.Revision <= before.Revision ||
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
	colored := waitStatus("connected")
	if changed.Revision <= added.Revision || colored.Color != "#FFFFFF" {
		t.Fatalf("color was not published: %+v", changed)
	}
	if len(colored.Routes) != 1 || colored.Routes[0] != (remoteservers.RouteState{Kind: "ssh", Status: "in_use"}) {
		t.Fatalf("routes: %+v", colored.Routes)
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
	tooLong := `"` + strings.Repeat("é", 128) + `"`
	for name, code := range map[string]string{`"  "`: "invalid_request", tooLong: "name_too_long", "\"\xff\"": "invalid_request"} {
		invalid := call(owner, "servers.rename", fmt.Sprintf(`{"id":%q,"displayName":%s}`, row.ID, name))
		if invalid.Error == nil || invalid.Error.Code != code {
			t.Errorf("rename to %q: %+v, want %s", name, invalid, code)
		}
	}
	missing := call(owner, "servers.rename", fmt.Sprintf(`{"id":%q,"displayName":"Missing"}`, testRemoteProfileID))
	if missing.Error == nil || missing.Error.Code != "registry_unavailable" {
		t.Errorf("unexpected rename for unknown server: %+v", missing)
	}
	peerListing := call(peer, "servers.list", "{}")
	wantOK(peerListing)
	var peerResult struct {
		Servers      []remoteservers.Row
		ColorPalette []string
	}
	if json.Unmarshal(peerListing.Result, &peerResult) != nil || len(peerResult.Servers) != 1 ||
		peerResult.Servers[0].Color != "" || peerResult.Servers[0].Routes != nil || peerResult.ColorPalette != nil {
		t.Fatalf("peer could read local colors or routes: %s", peerListing.Result)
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

	registry.Close()
	<-second.closed
	registry = remoteservers.New(dir, h.peer(), h.invalidateRemoteServers, nil, profileReader, connect)
	h.remoteServers = registry
	t.Cleanup(registry.Close)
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
	saved, err := remoteservers.Load(registry.Path(), h.identity.ServerID)
	if err != nil || len(saved) != 0 {
		t.Fatalf("remove was not persisted: %+v, %v", saved, err)
	}

	for name, code := range map[string]string{tooLong: "name_too_long", "\"\xff\"": "invalid_request"} {
		invalid := call(owner, "servers.add", fmt.Sprintf(`{"profileID":%q,"displayName":%s}`, testRemoteProfileID, name))
		if invalid.Error == nil || invalid.Error.Code != code {
			t.Fatalf("add with name %q: %+v, want %s", name, invalid, code)
		}
	}
	for _, test := range []struct{ input, want string }{{"  Desk Mac  ", "Desk Mac"}, {"  ", "mini"}} {
		added := call(owner, "servers.add", fmt.Sprintf(`{"profileID":%q,"displayName":%q}`, testRemoteProfileID, test.input))
		wantOK(added)
		var row remoteservers.Row
		if json.Unmarshal(added.Result, &row) != nil || row.DisplayName != test.want {
			t.Fatalf("add with name %q: %s", test.input, added.Result)
		}
		attempt := nextAttempt()
		wantOK(call(owner, "servers.remove", fmt.Sprintf(`{"id":%q}`, row.ID)))
		<-attempt.closed
	}
}

func TestRemoteServersAddByAddressAndCode(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	h, err := newHostServices(dir, "local-epoch")
	if err != nil {
		t.Fatal(err)
	}
	registry := remoteservers.New(dir, h.peer(), h.invalidateRemoteServers, nil, h.remoteServerProfile, nil)
	h.remoteServers = registry
	t.Cleanup(registry.Close)
	owner := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	call := func(payload string) *hostapi.Error {
		return h.execute(owner, hostapi.Request{Version: 1, ID: "fixture", Identity: &h.identity, Method: "servers.add", Payload: json.RawMessage(payload)}).Error
	}

	for _, payload := range []string{
		`{}`,
		`{"displayName":"mini"}`,
		`{"address":"mini.local"}`,
		`{"code":"ABCD-EFGH-JKLM"}`,
		`{"address":"  ","code":"ABCD-EFGH-JKLM"}`,
		`{"profileID":"` + testRemoteProfileID + `","address":"mini.local","code":"ABCD-EFGH-JKLM"}`,
		`{"profileID":"` + testRemoteProfileID + `","code":"ABCD-EFGH-JKLM"}`,
	} {
		if got := call(payload); got == nil || got.Code != "invalid_request" || got.Phase != "" {
			t.Errorf("%s: %+v", payload, got)
		}
	}
	// A public address gets as far as dialling, and no further.
	got := call(`{"address":" 203.0.113.7 ","code":"ABCD-EFGH-JKLM"}`)
	if got == nil || got.Code != "public_address" || got.Phase != "connect" {
		t.Fatalf("public address: %+v", got)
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
			start := func() *remoteservers.Registry {
				registry := remoteservers.New(dir, h.peer(), h.invalidateRemoteServers, nil,
					func(_ context.Context, id string) (sshprofile.Profile, string) {
						return sshprofile.Profile{ID: id, DisplayName: "Mini", Address: "mini.test"}, ""
					},
					func(ctx context.Context, profile sshprofile.Profile, remoteSocket string) (*remoteservers.Link, remoteservers.Failure) {
						if holdRetry.Load() {
							close(attemptStarted)
							select {
							case <-proceed:
							case <-ctx.Done():
								return nil, remoteservers.Failure{Code: "connection_lost", Phase: "connect"}
							}
						}
						return remoteservers.Connect(ctx, fake, remoteservers.DefaultSocket, profile, remoteSocket)
					})
				t.Cleanup(registry.Close)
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
			if rows, code := registry.List(); code != "" || len(rows) != 0 {
				t.Fatalf("Add exposed rows: %+v, %q", rows, code)
			}
			if _, err := os.Stat(registryPath); !os.IsNotExist(err) {
				t.Fatalf("Add created registry state: %v", err)
			}
			registry.Close()

			pin := remoteservers.SavedServer{
				ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", ProfileID: testRemoteProfileID,
				DisplayName: "Mini", InstallationID: testRemoteInstallation,
			}
			if err := remoteservers.Save(registryPath, []remoteservers.SavedServer{pin}); err != nil {
				t.Fatal(err)
			}
			registry = start()
			wait := func(status string) remoteservers.Row {
				t.Helper()
				for {
					listing := call("servers.list", "{}")
					var result struct{ Servers []remoteservers.Row }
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
			assertMismatch := func(row remoteservers.Row) {
				t.Helper()
				if row.Endpoint != nil || row.Reason == nil || row.Reason.Code != fixture.code || row.SavedServer != pin {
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
			pin.Color = remoteservers.Palette[0]
			if reconnected.Endpoint == nil || reconnected.Endpoint.Epoch != testRemoteEpoch ||
				reconnected.Reason != nil || reconnected.SavedServer != pin {
				t.Fatalf("Retry did not reconnect to the matching pin: %+v", reconnected)
			}
		})
	}
}

func TestRemoteServersToggleEnabled(t *testing.T) {
	t.Parallel()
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
	connect := func(_ context.Context, _ sshprofile.Profile, _ string) (*remoteservers.Link, remoteservers.Failure) {
		connectCalls.Add(1)
		a := attempt{make(chan struct{}), make(chan struct{})}
		attempts <- a
		return &remoteservers.Link{
			Info:       remoteservers.Probe{Version: remoteservers.Version{Hostname: "book", ProtocolVersion: hostapi.TerminalProtocolVersion, Build: "build", DeviceKind: "laptop"}, InstallationID: testRemoteInstallation, Epoch: testRemoteEpoch},
			SocketPath: "/tmp/fake/book",
			Exited:     a.exited,
			Close:      func() { close(a.closed) },
		}, remoteservers.Failure{}
	}
	profileReader := func(_ context.Context, id string) (sshprofile.Profile, string) {
		return sshprofile.Profile{ID: id, DisplayName: "Book", Address: "book.test"}, ""
	}
	startRegistry := func() *remoteservers.Registry {
		registry := remoteservers.New(dir, h.peer(), h.invalidateRemoteServers, nil, profileReader, connect)
		h.remoteServers = registry
		return registry
	}
	registry := startRegistry()
	defer func() { registry.Close() }()

	peer := context.Background()
	owner := context.WithValue(peer, hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	call := func(ctx context.Context, method, payload string) hostapi.Response {
		return h.execute(ctx, hostapi.Request{Version: 1, ID: "toggle", Identity: &h.identity, Method: method, Payload: json.RawMessage(payload)})
	}
	list := func() (hostapi.Response, []remoteservers.Row) {
		t.Helper()
		resp := call(owner, "servers.list", "{}")
		var result struct {
			Servers []remoteservers.Row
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
	waitStatus := func(status string) remoteservers.Row {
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
	var row remoteservers.Row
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
	registry.Close()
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
	registry.Close()
	registry = startRegistry()
	wantOK(call(owner, "servers.remove", fmt.Sprintf(`{"id":%q}`, row.ID)))
	_, empty := list()
	if len(empty) != 0 {
		t.Fatalf("expected empty list after removing off server: %+v", empty)
	}
}

func TestRemoteServersRapidToggleWaitsForPreviousForwardToClose(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	h, err := newHostServices(dir, "local-epoch")
	if err != nil {
		t.Fatal(err)
	}
	releaseFirstClose := make(chan struct{})
	firstClosing := make(chan struct{})
	secondStarted := make(chan struct{})
	var connectCalls atomic.Int32
	connect := func(_ context.Context, _ sshprofile.Profile, _ string) (*remoteservers.Link, remoteservers.Failure) {
		n := connectCalls.Add(1)
		if n == 2 {
			close(secondStarted)
		}
		return &remoteservers.Link{
			Info:       remoteservers.Probe{Version: remoteservers.Version{Hostname: "book", ProtocolVersion: hostapi.TerminalProtocolVersion, Build: "build", DeviceKind: "laptop"}, InstallationID: testRemoteInstallation, Epoch: testRemoteEpoch},
			SocketPath: "/tmp/fake/book",
			Exited:     make(chan struct{}),
			Close: func() {
				if n == 1 {
					close(firstClosing)
					<-releaseFirstClose
				}
			},
		}, remoteservers.Failure{}
	}
	profileReader := func(_ context.Context, id string) (sshprofile.Profile, string) {
		return sshprofile.Profile{ID: id, DisplayName: "Book", Address: "book.test"}, ""
	}
	registry := remoteservers.New(dir, h.peer(), h.invalidateRemoteServers, nil, profileReader, connect)
	h.remoteServers = registry
	defer func() {
		select {
		case <-releaseFirstClose:
		default:
			close(releaseFirstClose)
		}
		registry.Close()
	}()

	owner := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	call := func(method, payload string) hostapi.Response {
		return h.execute(owner, hostapi.Request{Version: 1, ID: "rapid", Identity: &h.identity, Method: method, Payload: json.RawMessage(payload)})
	}
	added := call("servers.add", fmt.Sprintf(`{"profileID":%q}`, testRemoteProfileID))
	if added.Error != nil {
		t.Fatal(added.Error)
	}
	var row remoteservers.Row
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
		rows, code := registry.List()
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

func TestRemoteServersProfileMethods(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	h, err := newHostServices(dir, "local-epoch")
	if err != nil {
		t.Fatal(err)
	}
	connect := func(context.Context, sshprofile.Profile, string) (*remoteservers.Link, remoteservers.Failure) {
		return &remoteservers.Link{
			Info:       remoteservers.Probe{InstallationID: testRemoteInstallation, Epoch: testRemoteEpoch},
			SocketPath: "/tmp/fake/forward", Exited: make(chan struct{}), Close: func() {},
		}, remoteservers.Failure{}
	}
	profileReader := func(_ context.Context, id string) (sshprofile.Profile, string) {
		return sshprofile.Profile{ID: id, DisplayName: "Mini", Address: "mini.test"}, ""
	}
	registry := remoteservers.New(dir, h.peer(), h.invalidateRemoteServers, nil, profileReader, connect)
	h.remoteServers = registry
	t.Cleanup(registry.Close)
	row, failure := registry.Add(context.Background(), testRemoteProfileID, "")
	if failure.Code != "" {
		t.Fatal(failure)
	}
	call := func(owner bool, method, payload string) hostapi.Response {
		ctx := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: owner})
		return h.execute(ctx, hostapi.Request{Version: 1, ID: "fixture", Identity: &h.identity, Method: method, Payload: json.RawMessage(payload)})
	}
	var info hostapi.Info
	if got := call(true, "server.info", "{}"); json.Unmarshal(got.Result, &info) != nil ||
		!slices.Contains(info.Methods, "servers.setProfile") || !slices.Contains(info.Methods, "servers.removeProfile") {
		t.Fatalf("not advertised: %s", got.Result)
	}

	const other = "E644173E-436D-4202-AC5B-12314CBD29E4"
	set := fmt.Sprintf(`{"id":%q,"profileID":%q}`, row.ID, other)
	remove := fmt.Sprintf(`{"id":%q}`, row.ID)
	for method, payload := range map[string]string{"servers.setProfile": set, "servers.removeProfile": remove} {
		if got := call(false, method, payload); got.Error == nil || got.Error.Code != "local_owner_required" {
			t.Fatalf("unauthorized %s: %+v", method, got)
		}
	}
	for method, payloads := range map[string][]string{
		"servers.setProfile": {"null", remove, set[:len(set)-1] + `,"x":1}`, `{"id":"x","profileID":"` + other + `"}`,
			`{"id":"` + row.ID + `","profileID":"x"}`},
		"servers.removeProfile": {"null", set, `{"id":"x"}`},
	} {
		for _, payload := range payloads {
			if got := call(true, method, payload); got.Error == nil || got.Error.Code != "invalid_request" {
				t.Errorf("%s accepted %s: %+v", method, payload, got)
			}
		}
	}

	changed := call(true, "servers.setProfile", set)
	if rows, _ := registry.List(); changed.Error != nil || string(changed.Result) != "{}" ||
		changed.Revision != h.currentRevision() || rows[0].ProfileID != other {
		t.Fatalf("setProfile: %+v, %+v", changed, rows)
	}
	refused := call(true, "servers.removeProfile", remove)
	if refused.Error == nil || refused.Error.Code != "last_route" {
		t.Fatalf("removeProfile: %+v", refused)
	}
}
