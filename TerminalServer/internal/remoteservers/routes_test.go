package remoteservers

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"path/filepath"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

// report makes the Mac's server.info say where it can be reached.
func (m *testMac) report(t *testing.T, key string, port uint16, addresses ...hostapi.NetworkAddress) {
	t.Helper()
	listed, err := json.Marshal(hostapi.NetworkInfo{Port: int(port), Key: key, Addresses: addresses})
	if err != nil {
		t.Fatal(err)
	}
	frames := goodRemoteProbeFrames()
	frames.info = strings.Replace(frames.info, `"directOwnerGUI":false`, fmt.Sprintf(`"directOwnerGUI":false,"network":%s`, listed), 1)
	m.frames.Store(&frames)
}

func address(host, kind string) hostapi.NetworkAddress {
	return hostapi.NetworkAddress{Address: host, Kind: kind}
}

func TestRemoteServersLearnOnlyFromTheSavedKey(t *testing.T) {
	t.Parallel()
	var changes atomic.Int32
	dir := t.TempDir()
	registry := newRegistry(dir, testViewer.ID, func() uint64 { return uint64(changes.Add(1)) }, nil, testRemoteProfile, nil, func() bool { return true })
	t.Cleanup(registry.Close)
	saved := testSavedNetwork()
	entry := &remoteServerEntry{row: Row{SavedServer: SavedServer{
		ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", DisplayName: "Mini", InstallationID: testRemoteInstallation, Network: saved,
	}}}
	registry.entries = []*remoteServerEntry{entry}

	reported := []hostapi.NetworkAddress{
		address("192.168.1.4", "lan"), address("8.8.8.8", "lan"), address("example.com", "lan"), address("mini.local", "lan"),
		address("mini.local/x.local", "lan"), address("10.0.0.2", "ssh"), address("100.64.0.3", "vpn"),
	}
	registry.learn(t.Context(), entry, &hostapi.NetworkInfo{Key: "another", Port: 9, Addresses: reported})
	registry.learn(t.Context(), entry, nil)
	// A Mac added over SSH reports its addresses too, and stays on SSH.
	overSSH := &remoteServerEntry{row: Row{SavedServer: SavedServer{ProfileID: testRemoteProfileID}}}
	registry.learn(t.Context(), overSSH, &hostapi.NetworkInfo{Key: saved.Key, Port: 9, Addresses: reported})
	if overSSH.row.Network != nil {
		t.Fatalf("a Mac on SSH got a network part: %+v", overSSH.row.Network)
	}
	if !reflect.DeepEqual(entry.row.Network, testSavedNetwork()) || changes.Load() != 0 {
		t.Fatalf("learnt from another key: %+v", entry.row.Network)
	}

	registry.learn(t.Context(), entry, &hostapi.NetworkInfo{Key: saved.Key, Port: 2800, Addresses: reported})
	want := []hostapi.NetworkAddress{address("192.168.1.4", "lan"), address("mini.local", "lan"), address("100.64.0.3", "vpn")}
	rows, err := Load(filepath.Join(dir, "remote-servers.json"), testViewer.ID)
	if err != nil || len(rows) != 1 || rows[0].Network.Port != 2800 || rows[0].Network.Typed != saved.Typed ||
		!slices.Equal(rows[0].Network.Addresses, want) || changes.Load() != 1 {
		t.Fatalf("saved %+v, %v, %d changes", rows, err, changes.Load())
	}
	// The same again, and a list with nothing to keep, change nothing.
	registry.learn(t.Context(), entry, &hostapi.NetworkInfo{Key: saved.Key, Port: 2800, Addresses: reported})
	registry.learn(t.Context(), entry, &hostapi.NetworkInfo{Key: saved.Key, Port: 2800, Addresses: []hostapi.NetworkAddress{address("8.8.8.8", "lan")}})
	if !slices.Equal(entry.row.Network.Addresses, want) || changes.Load() != 1 {
		t.Fatalf("%+v, %d changes", entry.row.Network, changes.Load())
	}
}

func TestRemoteServersListTheRoutes(t *testing.T) {
	t.Parallel()
	network := &SavedNetwork{Typed: "mini.lan", Addresses: []hostapi.NetworkAddress{
		address("100.64.0.3", "vpn"), address("192.168.1.4", "lan"), address("mini.local", "lan"),
	}}
	saved := SavedServer{Network: network}
	failed := map[string]int{"100.64.0.3": 0} // since it was added with a code
	for name, fixture := range map[string]struct {
		row  Row
		want []RouteState
	}{
		"in use, and what failed": {
			Row{SavedServer: saved, Status: "connected", Route: "lan", address: "192.168.1.4"},
			[]RouteState{{"lan", "192.168.1.4", "in_use"}, {"vpn", "100.64.0.3", "unreachable"}},
		},
		"a name that reached an unlisted address": {
			Row{SavedServer: saved, Status: "connected", Route: "lan", address: "10.0.0.9"},
			[]RouteState{{"lan", "192.168.1.4", "ready"}, {"lan", "10.0.0.9", "in_use"}, {"vpn", "100.64.0.3", "unreachable"}},
		},
		"offline": {
			Row{SavedServer: saved, Status: "offline", Route: "", address: "192.168.1.4"},
			[]RouteState{{"lan", "192.168.1.4", "ready"}, {"vpn", "100.64.0.3", "unreachable"}},
		},
		"off": {
			Row{SavedServer: saved, Status: "off"},
			[]RouteState{{"lan", "192.168.1.4", ""}, {"vpn", "100.64.0.3", ""}},
		},
		"nothing reported yet": {
			Row{SavedServer: SavedServer{Network: &SavedNetwork{Typed: "100.64.0.9"}}, Status: "connecting"},
			[]RouteState{{"vpn", "100.64.0.9", "ready"}},
		},
		"over SSH": {
			Row{SavedServer: SavedServer{ProfileID: testRemoteProfileID}, Status: "connected", Route: "ssh"}, nil,
		},
	} {
		if got := routes(&remoteServerEntry{row: fixture.row, unreachable: failed}); !slices.Equal(got, fixture.want) {
			t.Errorf("%s: %+v, want %+v", name, got, fixture.want)
		}
	}
}

func TestRemoteServersListWhatTheLastTriesFound(t *testing.T) {
	t.Parallel()
	var changes atomic.Int32
	dials := &fakeDials{}
	dials.answer = func(ctx context.Context, host string) (*Link, Failure) {
		if host != "100.64.0.1" {
			return refuse(ctx, host)
		}
		link := fakeNetworkLink("vpn", testRemoteInstallation, func() {})
		link.host, link.reached = host, host
		return link, Failure{}
	}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return uint64(changes.Add(1)) }, nil,
		testRemoteProfile, nil, func() bool { return true }, dials.configure,
		func(r *Registry) { r.timing.vpnAfter = 100 * time.Millisecond })
	t.Cleanup(registry.Close)

	want := []RouteState{{"lan", "10.0.0.1", "unreachable"}, {"vpn", "100.64.0.1", "in_use"}}
	if row := waitForRow(t, registry, "connected", ""); !slices.Equal(row.Routes, want) {
		t.Fatalf("routes: %+v, want %+v", row.Routes, want)
	}
	// A look that finds the same as before is not a change.
	before, dialled := changes.Load(), len(dials.seen())
	kickUntil(t, registry, func() bool { return len(dials.seen()) >= dialled+4 })
	if got := changes.Load(); got != before {
		t.Fatalf("%d changes from looks that found nothing new", got-before)
	}
}

func TestRemoteServersForgetWhatFailedWhileTheOtherMacWasOff(t *testing.T) {
	t.Parallel()
	var on atomic.Bool
	dials := &fakeDials{}
	dials.answer = func(ctx context.Context, host string) (*Link, Failure) {
		if !on.Load() {
			return refuse(ctx, host)
		}
		if host != "mini.local" {
			<-ctx.Done() // cancelled, as the name is quicker
			return refuse(ctx, host)
		}
		link := fakeNetworkLink("lan", testRemoteInstallation, func() {})
		link.host, link.reached = host, "fe80::1%en0"
		return link, Failure{}
	}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil,
		testRemoteProfile, nil, func() bool { return true }, dials.configure)
	t.Cleanup(registry.Close)

	down := []RouteState{{"lan", "10.0.0.1", "unreachable"}, {"vpn", "100.64.0.1", "unreachable"}}
	if row := waitForRow(t, registry, "offline", "network_unreachable"); !slices.Equal(row.Routes, down) {
		t.Fatalf("routes: %+v, want %+v", row.Routes, down)
	}
	on.Store(true)
	registry.Kick()
	up := []RouteState{{"lan", "10.0.0.1", "ready"}, {"lan", "mini.local", "in_use"}, {"vpn", "100.64.0.1", "ready"}}
	if row := waitForRow(t, registry, "connected", ""); !slices.Equal(row.Routes, up) {
		t.Fatalf("routes: %+v, want %+v", row.Routes, up)
	}
}

func TestRemoteServersSaveTheReportedAddresses(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	port := saved.Network.Port
	saved.Network.Typed = "127.0.0.1"
	mac.report(t, saved.Network.Key, port, address("127.0.0.1", "vpn"), address("::1", "vpn"))
	dir := savedDirect(t, saved, secret)
	registry := directRegistry(t, dir, nil)
	// Only the other Mac can tell that this address belongs to a VPN.
	if row := waitForRow(t, registry, "connected", ""); row.Route != "vpn" {
		t.Fatalf("row: %+v", row)
	}
	savedNetwork := func() SavedNetwork { return *savedIn(t, dir)[0].Network }
	eventually(t, func() bool {
		return slices.Equal(savedNetwork().Addresses, []hostapi.NetworkAddress{address("127.0.0.1", "vpn"), address("::1", "vpn")})
	})

	// A later check finds an address that is gone, and another port.
	next := startTestRelay(t, net.JoinHostPort("127.0.0.1", strconv.Itoa(mac.server.Status().Port)))
	_, other, err := net.SplitHostPort(next.address)
	if err != nil {
		t.Fatal(err)
	}
	moved, err := strconv.ParseUint(other, 10, 16)
	if err != nil {
		t.Fatal(err)
	}
	mac.report(t, saved.Network.Key, uint16(moved), address("127.0.0.1", "vpn"))
	kickUntil(t, registry, func() bool {
		now := savedNetwork()
		return now.Port == uint16(moved) && len(now.Addresses) == 1 && now.Typed == "127.0.0.1"
	})

	// The next connection uses what was saved while this one was up.
	row := waitForRow(t, registry, "connected", "")
	mac.relay.refuse()
	eventually(t, func() bool {
		reachFor(t, row)
		return next.accepted.Load() > 0
	})
	waitForRow(t, registry, "connected", "")
}
