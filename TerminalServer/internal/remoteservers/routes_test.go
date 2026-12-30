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
	both := SavedServer{ProfileID: testRemoteProfileID, Network: network}
	failed := map[string]bool{"100.64.0.3": true, "ssh": true}
	for name, fixture := range map[string]struct {
		row  Row
		want []RouteState
	}{
		"in use, and what failed": {
			Row{SavedServer: both, Status: "connected", Route: "lan", address: "192.168.1.4"},
			[]RouteState{{"lan", "192.168.1.4", "in_use"}, {"vpn", "100.64.0.3", "unreachable"}, {"ssh", "", "unreachable"}},
		},
		"over SSH": {
			Row{SavedServer: both, Status: "connected", Route: "ssh"},
			[]RouteState{{"lan", "192.168.1.4", "ready"}, {"vpn", "100.64.0.3", "unreachable"}, {"ssh", "", "in_use"}},
		},
		"a name that reached an unlisted address": {
			Row{SavedServer: both, Status: "connected", Route: "lan", address: "10.0.0.9"},
			[]RouteState{
				{"lan", "192.168.1.4", "ready"}, {"lan", "10.0.0.9", "in_use"}, {"vpn", "100.64.0.3", "unreachable"},
				{"ssh", "", "unreachable"},
			},
		},
		"offline": {
			Row{SavedServer: both, Status: "offline", Route: "", address: "192.168.1.4"},
			[]RouteState{{"lan", "192.168.1.4", "ready"}, {"vpn", "100.64.0.3", "unreachable"}, {"ssh", "", "unreachable"}},
		},
		"off": {
			Row{SavedServer: both, Status: "off"},
			[]RouteState{{"lan", "192.168.1.4", ""}, {"vpn", "100.64.0.3", ""}, {"ssh", "", ""}},
		},
		"nothing reported yet": {
			Row{SavedServer: SavedServer{Network: &SavedNetwork{Typed: "100.64.0.9"}}, Status: "connecting"},
			[]RouteState{{"vpn", "100.64.0.9", "ready"}},
		},
		"SSH only": {
			Row{SavedServer: SavedServer{ProfileID: testRemoteProfileID}, Status: "connecting"},
			[]RouteState{{"ssh", "", "unreachable"}},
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
	registry := newRegistry(savedRoutes(t, true), testViewer.ID, func() uint64 { return uint64(changes.Add(1)) }, nil,
		testRemoteProfile, nil, func() bool { return true }, dials.configure,
		func(r *Registry) { r.timing.vpnAfter, r.timing.sshAfter = 100*time.Millisecond, time.Hour })
	t.Cleanup(registry.Close)

	want := []RouteState{{"lan", "10.0.0.1", "unreachable"}, {"vpn", "100.64.0.1", "in_use"}, {"ssh", "", "ready"}}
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
	_, other, err := net.SplitHostPort(startTestRelay(t, mac.relay.address).address)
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
}
