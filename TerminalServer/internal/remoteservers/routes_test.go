package remoteservers

import (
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

func TestRemoteServersSaveTheReportedAddresses(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	port := saved.Network.Port
	saved.Network.Typed = "127.0.0.1"
	mac.report(t, saved.Network.Key, port, address("127.0.0.1", "lan"), address("10.255.0.1", "vpn"))
	dir := savedDirect(t, saved, secret)
	registry := directRegistry(t, dir, nil)
	waitForRow(t, registry, "connected", "")
	savedNetwork := func() SavedNetwork { return *savedIn(t, dir)[0].Network }
	eventually(t, func() bool {
		return slices.Equal(savedNetwork().Addresses, []hostapi.NetworkAddress{address("127.0.0.1", "lan"), address("10.255.0.1", "vpn")})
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
	mac.report(t, saved.Network.Key, uint16(moved), address("127.0.0.1", "lan"))
	kickUntil(t, registry, func() bool {
		now := savedNetwork()
		return now.Port == uint16(moved) && len(now.Addresses) == 1 && now.Typed == "127.0.0.1"
	})
}
