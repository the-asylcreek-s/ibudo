package remoteservers

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"sync"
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
	t.Parallel()
	path := filepath.Join(t.TempDir(), "remote-servers.json")
	want := SavedServer{
		ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", ProfileID: testRemoteProfileID,
		DisplayName: "mini", InstallationID: testRemoteInstallation, Color: "#2288AA",
	}
	if err := Save(path, []SavedServer{want}); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(path)
	if err != nil || info.Mode().Perm() != 0600 {
		t.Fatalf("registry file permissions: %v, %v", info, err)
	}
	rows, err := Load(path, "local")
	if err != nil || len(rows) != 1 || rows[0] != want {
		t.Fatalf("load: %+v, %v", rows, err)
	}
	want.Disabled = true
	if err := Save(path, []SavedServer{want}); err != nil {
		t.Fatal(err)
	}
	rows, err = Load(path, "local")
	if err != nil || len(rows) != 1 || rows[0] != want || !rows[0].Disabled {
		t.Fatalf("load disabled: %+v, %v", rows, err)
	}
	if _, err := Load(path, testRemoteInstallation); err == nil {
		t.Fatal("accepted a saved pin matching the local installation")
	}
}

func testSavedNetwork() *SavedNetwork {
	return &SavedNetwork{
		Key: base64.RawURLEncoding.EncodeToString(make([]byte, 32)), Port: 2704,
		Addresses: []hostapi.NetworkAddress{
			{Address: "10.0.10.10", Kind: "lan"}, {Address: "fd00::1", Kind: "vpn"}, {Address: "mini.local", Kind: "lan"},
		}, Typed: "10.0.10.10",
	}
}

func TestRemoteServersFileCarriesVersion1Forward(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "remote-servers.json")
	const old = `{"version":1,"servers":[{"id":"1E21EFD0-BB80-49F4-998A-C24B4CCE2179",` +
		`"profileID":"D644173E-436D-4202-AC5B-12314CBD29E4","displayName":"mini",` +
		`"installationID":"11111111111111111111111111111111","color":"#2288AA","disabled":true}]}`
	if err := os.WriteFile(path, []byte(old), 0600); err != nil {
		t.Fatal(err)
	}
	rows, err := Load(path, "local")
	if err != nil {
		t.Fatal(err)
	}
	if err := Save(path, rows); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(path)
	if want := strings.Replace(old, `"version":1`, `"version":2`, 1); err != nil || string(data) != want {
		t.Fatalf("saved %s, %v, want %s", data, err, want)
	}
	if again, err := Load(path, "local"); err != nil || !slices.Equal(again, rows) {
		t.Fatalf("load version 2: %+v, %v", again, err)
	}
}

func TestRemoteServersFileRowsNeedEitherAProfileOrANetwork(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "remote-servers.json")
	load := func(rows ...SavedServer) ([]SavedServer, error) {
		t.Helper()
		if err := Save(path, rows); err != nil {
			t.Fatal(err)
		}
		return Load(path, "local")
	}
	first := SavedServer{
		ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", DisplayName: "mini",
		InstallationID: testRemoteInstallation, Network: testSavedNetwork(),
	}
	second := SavedServer{
		ID: "2E21EFD0-BB80-49F4-998A-C24B4CCE2179", DisplayName: "studio",
		InstallationID: testRemoteEpoch, Network: testSavedNetwork(),
	}
	want := []SavedServer{first, second}
	if rows, err := load(want...); err != nil || !reflect.DeepEqual(rows, want) {
		t.Fatalf("two rows without a profile: %+v, %v", rows, err)
	}
	neither := first
	neither.Network = nil
	if rows, err := load(neither); err == nil {
		t.Fatalf("accepted a row with no way to reach it: %+v", rows)
	}
	both := first
	both.ProfileID = testRemoteProfileID
	if rows, err := load(both); err == nil {
		t.Fatalf("accepted a row with two ways to reach it: %+v", rows)
	}
	for name, spoil := range map[string]func(*SavedNetwork){
		"no key":            func(n *SavedNetwork) { n.Key = "" },
		"short key":         func(n *SavedNetwork) { n.Key = n.Key[:42] },
		"padded key":        func(n *SavedNetwork) { n.Key += "=" },
		"no port":           func(n *SavedNetwork) { n.Port = 0 },
		"no addresses":      func(n *SavedNetwork) { n.Addresses, n.Typed = nil, "" },
		"typed URL":         func(n *SavedNetwork) { n.Typed = "https://mini.local" },
		"too many":          func(n *SavedNetwork) { n.Addresses = slices.Repeat(n.Addresses[:1], 33) },
		"empty address":     func(n *SavedNetwork) { n.Addresses[0].Address = "" },
		"address with port": func(n *SavedNetwork) { n.Addresses[0].Address = "mini.local:2704" },
		"URL":               func(n *SavedNetwork) { n.Addresses[0].Address = "https://mini.local" },
		"long name":         func(n *SavedNetwork) { n.Addresses[0].Address = strings.Repeat("a", 254) },
		"unknown kind":      func(n *SavedNetwork) { n.Addresses[0].Kind = "ssh" },
	} {
		row := first
		row.Network = testSavedNetwork()
		spoil(row.Network)
		if _, err := load(row); err == nil {
			t.Errorf("accepted %s: %+v", name, row.Network)
		}
	}
	// JSON cannot carry a port above 65535 into the field at all.
	row, err := json.Marshal(first)
	if err != nil {
		t.Fatal(err)
	}
	data := `{"version":2,"servers":[` + strings.Replace(string(row), `"port":2704`, `"port":65536`, 1) + `]}`
	if err := os.WriteFile(path, []byte(data), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := Load(path, "local"); err == nil {
		t.Fatal("accepted port 65536")
	}
}

func TestRemoteServersListLeavesOutTheNetworkPart(t *testing.T) {
	t.Parallel()
	dir, pin := savedTestRemote(t)
	path := filepath.Join(dir, "remote-servers.json")
	pin.ProfileID, pin.Network, pin.Disabled = "", testSavedNetwork(), true
	if err := Save(path, []SavedServer{pin}); err != nil {
		t.Fatal(err)
	}
	registry := newRegistry(dir, "local", func() uint64 { return 0 }, nil, testRemoteProfile, nil, func() bool { return true })
	t.Cleanup(registry.Close)

	if rows, code := registry.List(); code != "" || len(rows) != 1 || rows[0].Network != nil {
		t.Fatalf("list: %+v, %q", rows, code)
	}
	// Listing and saving again must not lose it.
	if code := registry.Rename(pin.ID, "Studio"); code != "" {
		t.Fatal(code)
	}
	if saved, err := Load(path, "local"); err != nil || len(saved) != 1 || !reflect.DeepEqual(saved[0].Network, pin.Network) {
		t.Fatalf("saved: %+v, %v", saved, err)
	}
}

func TestRemoteServersRouteLastsAsLongAsTheConnection(t *testing.T) {
	t.Parallel()
	dir, pin := savedTestRemote(t)
	probe := Probe{InstallationID: pin.InstallationID, Epoch: testRemoteEpoch}
	var down atomic.Bool
	check := func() (Probe, string) {
		if down.Load() {
			return Probe{}, "connection_lost"
		}
		return probe, ""
	}
	registry := newRegistry(dir, "local", func() uint64 { return 0 }, nil, testRemoteProfile,
		func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
			info, code := check()
			if code != "" {
				return nil, Failure{code, "connect"}
			}
			return &Link{
				Info: info, SocketPath: "/tmp/fake", Exited: make(chan struct{}),
				probe: func(context.Context) (Probe, string) { return check() }, Close: func() {},
			}, Failure{}
		}, func() bool { return false })
	t.Cleanup(registry.Close)

	row := func() Row {
		rows, _ := registry.List()
		return rows[0]
	}
	connected := func() bool { return row().Status == "connected" }
	expectNoRoute := func(after string) {
		t.Helper()
		if got := row(); got.Route != "" || got.Endpoint != nil {
			t.Fatalf("after %s: %+v", after, got)
		}
	}
	expectRoute := func() {
		t.Helper()
		eventually(t, connected)
		if got := row().Route; got != "ssh" {
			t.Fatalf("connected route = %q, want ssh", got)
		}
	}

	expectRoute()
	down.Store(true)
	kickUntil(t, registry, func() bool { return !connected() })
	expectNoRoute("a drop")

	down.Store(false)
	kickUntil(t, registry, connected)
	expectRoute()
	if code := registry.SetEnabled(pin.ID, false); code != "" {
		t.Fatal(code)
	}
	expectNoRoute("turning off")

	if code := registry.SetEnabled(pin.ID, true); code != "" {
		t.Fatal(code)
	}
	expectRoute()
	registry.mu.Lock()
	entry := registry.entries[0]
	registry.mu.Unlock()
	// Reached directly: waiting out the reconnect budget would take minutes.
	registry.giveUp(t.Context(), entry, "connection_lost")
	expectNoRoute("giving up")
}

// shortBudget gives up on a server after this much failing.
func shortBudget(budget time.Duration) func(*Registry) {
	return func(r *Registry) { r.timing.budget = budget }
}

func TestRemoteServersTurnOffAfterReconnectBudget(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "remote-servers.json")
	pin := SavedServer{
		ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", ProfileID: testRemoteProfileID,
		DisplayName: "Mini", InstallationID: testRemoteInstallation,
	}
	if err := Save(path, []SavedServer{pin}); err != nil {
		t.Fatal(err)
	}
	var connectCalls atomic.Int32
	connect := func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
		connectCalls.Add(1)
		return nil, Failure{"connection_lost", "connect"}
	}
	events := make(chan activity.Event, 1)
	registry := newRegistry(dir, "local", func() uint64 { return 0 },
		func(event activity.Event) { events <- event },
		testRemoteProfile, connect, func() bool { return true }, shortBudget(500*time.Millisecond))
	t.Cleanup(registry.Close)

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
	rows, code := registry.List()
	if code != "" || len(rows) != 1 || rows[0].Status != "off" || !rows[0].Disabled || rows[0].Reason != nil {
		t.Fatalf("row after giving up: %+v, %q", rows, code)
	}
	if saved, err := Load(path, "local"); err != nil || len(saved) != 1 || !saved[0].Disabled {
		t.Fatalf("saved after giving up: %+v, %v", saved, err)
	}

	if code := registry.SetEnabled(pin.ID, true); code != "" {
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

func testRemoteProfile(_ context.Context, id string) (sshprofile.Profile, string) {
	return sshprofile.Profile{ID: id, DisplayName: "Mini", Address: "mini.test"}, ""
}

func savedTestRemote(t *testing.T) (dir string, pin SavedServer) {
	t.Helper()
	dir = t.TempDir()
	pin = SavedServer{
		ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", ProfileID: testRemoteProfileID,
		DisplayName: "Mini", InstallationID: testRemoteInstallation,
	}
	if err := Save(filepath.Join(dir, "remote-servers.json"), []SavedServer{pin}); err != nil {
		t.Fatal(err)
	}
	return dir, pin
}

// kickUntil kicks every few milliseconds until done reports true.
func kickUntil(t *testing.T, registry *Registry, done func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !done() {
		if time.Now().After(deadline) {
			t.Fatal("condition not reached by kicking")
		}
		registry.Kick()
		time.Sleep(5 * time.Millisecond)
	}
}

func TestRemoteServersKeepTryingWhileOffline(t *testing.T) {
	dir, pin := savedTestRemote(t)
	var connectCalls atomic.Int32
	events := make(chan activity.Event, 1)
	registry := newRegistry(dir, "local", func() uint64 { return 0 },
		func(event activity.Event) { events <- event }, testRemoteProfile,
		func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
			connectCalls.Add(1)
			return nil, Failure{"ssh_failed", "connect"}
		}, func() bool { return false }, shortBudget(time.Nanosecond))
	t.Cleanup(registry.Close)

	kickUntil(t, registry, func() bool { return connectCalls.Load() >= 4 })
	select {
	case event := <-events:
		t.Fatalf("gave up while offline: %+v", event)
	default:
	}
	rows, code := registry.List()
	if code != "" || len(rows) != 1 || rows[0].ID != pin.ID || rows[0].Disabled || rows[0].Status == "off" {
		t.Fatalf("row after offline attempts: %+v, %q", rows, code)
	}
}

func TestRemoteServersKickDoesNotResetReconnectBudget(t *testing.T) {
	dir, _ := savedTestRemote(t)
	var connectCalls atomic.Int32
	events := make(chan activity.Event, 1)
	registry := newRegistry(dir, "local", func() uint64 { return 0 },
		func(event activity.Event) { events <- event }, testRemoteProfile,
		func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
			connectCalls.Add(1)
			time.Sleep(100 * time.Millisecond)
			return nil, Failure{"ssh_failed", "connect"}
		}, func() bool { return true }, shortBudget(350*time.Millisecond))
	t.Cleanup(registry.Close)

	// Each kick skips the backoff, so only the 100 ms attempts count: about four of them use the budget.
	kickUntil(t, registry, func() bool { return len(events) == 1 })
	if calls := connectCalls.Load(); calls < 3 || calls > 5 {
		t.Fatalf("connect calls before giving up = %d, want 3 to 5", calls)
	}
}

func TestRemoteServersKickProbesHealthyLinkWithoutReconnecting(t *testing.T) {
	dir, pin := savedTestRemote(t)
	var connectCalls, probes, closes atomic.Int32
	probe := Probe{InstallationID: pin.InstallationID, Epoch: testRemoteEpoch}
	registry := newRegistry(dir, "local", func() uint64 { return 0 }, nil, testRemoteProfile,
		func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
			connectCalls.Add(1)
			return &Link{
				Info: probe, SocketPath: "/tmp/fake", Exited: make(chan struct{}),
				probe: func(context.Context) (Probe, string) { probes.Add(1); return probe, "" },
				Close: func() { closes.Add(1) },
			}, Failure{}
		}, func() bool { return true })
	t.Cleanup(registry.Close)

	// The second probe shows the monitor handled the first result and kept the link.
	for want := int32(1); want <= 2; want++ {
		kickUntil(t, registry, func() bool { return probes.Load() >= want })
	}
	if connectCalls.Load() != 1 || closes.Load() != 0 {
		t.Fatalf("connects = %d, closes = %d, want 1 and 0", connectCalls.Load(), closes.Load())
	}
}

func TestRemoteServersReconnectAfterAddReusesRemoteSocket(t *testing.T) {
	probe := Probe{InstallationID: testRemoteInstallation, Epoch: testRemoteEpoch}
	sockets := make(chan string, 2)
	var dropped sync.Once
	exited := make(chan struct{})
	registry := newRegistry(t.TempDir(), "local", func() uint64 { return 0 }, nil, testRemoteProfile,
		func(_ context.Context, _ sshprofile.Profile, remoteSocket string) (*Link, Failure) {
			sockets <- remoteSocket
			link := &Link{
				Info: probe, SocketPath: "/tmp/fake", RemoteSocket: "/Users/mini/.ibudo/server.sock", Exited: make(chan struct{}),
				probe: func(context.Context) (Probe, string) { return probe, "" }, Close: func() {},
			}
			dropped.Do(func() { link.Exited = exited })
			return link, Failure{}
		}, func() bool { return true })
	t.Cleanup(registry.Close)

	if _, failure := registry.Add(t.Context(), testRemoteProfileID, ""); failure.Code != "" {
		t.Fatal(failure)
	}
	if got := <-sockets; got != "" {
		t.Fatalf("add connected with socket %q, want discovery", got)
	}
	close(exited)
	kickUntil(t, registry, func() bool { return len(sockets) == 1 })
	if got := <-sockets; got != "/Users/mini/.ibudo/server.sock" {
		t.Fatalf("reconnect used socket %q, want the added link's", got)
	}
}
