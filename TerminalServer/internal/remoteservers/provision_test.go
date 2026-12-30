package remoteservers

import (
	"context"
	"net"
	"path/filepath"
	"slices"
	"strconv"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/network"
	"ibudo-terminal-server/internal/sshprofile"
)

// sshDoor is what SSH reaches of mac.
type sshDoor struct {
	mac, fixture  *testMac // the fixture answers what arrives over SSH
	asked, checks atomic.Int32
	suspect       chan struct{} // asks the link in use for a check, and nothing else
}

func newSSHDoor(mac *testMac) *sshDoor {
	door := &sshDoor{mac: mac, fixture: &testMac{reply: "ssh"}, suspect: make(chan struct{}, 1)}
	frames := goodRemoteProbeFrames()
	door.fixture.frames.Store(&frames)
	door.fixture.provision = func(peer network.Peer) (network.Provisioned, error) {
		door.asked.Add(1)
		reply, err := mac.server.Provision(peer)
		// The server lists this Mac's real addresses, which a test must not dial. The public one
		// is for the viewing Mac to drop.
		reply.Addresses = []hostapi.NetworkAddress{address("127.0.0.1", "lan"), address("8.8.8.8", "lan")}
		reply.Port = int(mac.port())
		return reply, err
	}
	return door
}

func (m *testMac) port() uint16 {
	_, port, _ := net.SplitHostPort(m.relay.address)
	number, _ := strconv.ParseUint(port, 10, 16)
	return uint16(number)
}

func (m *testMac) key(t *testing.T) string {
	t.Helper()
	status, err := m.server.Status()
	if err != nil {
		t.Fatal(err)
	}
	return status.Key
}

// allowNetwork makes server.info over SSH say where the Mac can be reached.
func (d *sshDoor) allowNetwork(t *testing.T) {
	t.Helper()
	d.fixture.report(t, d.mac.key(t), d.mac.port(), address("127.0.0.1", "lan"))
}

func (d *sshDoor) registry(t *testing.T, dir string) *Registry {
	t.Helper()
	connect := func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
		link := sshStandInTo(t, d.fixture)
		probe, dial, pinned := link.probe, dialUnix(link.SocketPath), link.Info
		link.probe = func(ctx context.Context) (Probe, string) {
			d.checks.Add(1)
			return probe(ctx)
		}
		link.provision = func(ctx context.Context, self network.Peer) network.Provisioned {
			return requestProvision(ctx, dial, pinned, self)
		}
		link.Suspect = d.suspect
		return link, Failure{}
	}
	return profileRegistry(t, dir, connect, func(r *Registry) { r.self = testViewer })
}

// checked waits until count more checks have run to their end.
func (d *sshDoor) checked(t *testing.T, registry *Registry, count int32) {
	t.Helper()
	// The one after the last has only started when the last has ended.
	want := d.checks.Load() + count + 1
	kickUntil(t, registry, func() bool { return d.checks.Load() >= want })
}

func onlySSH(t *testing.T, registry *Registry, dir string) {
	t.Helper()
	var row Row
	eventually(t, func() bool {
		row = waitForRow(t, registry, "connected", "")
		return len(row.Routes) == 1
	})
	if row.Route != "ssh" || row.Routes[0].Kind != "ssh" || savedIn(t, dir)[0].Network != nil ||
		len(loadKeys(filepath.Join(dir, keysName))) != 0 {
		t.Fatalf("row: %+v, saved: %+v", row, savedIn(t, dir))
	}
}

func TestRemoteServersAskForTheNetworkOverSSH(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	door := newSSHDoor(mac)
	dir, _ := savedTestRemote(t)
	registry := door.registry(t, dir)
	before := waitForRow(t, registry, "connected", "")

	// The other Mac does not allow connections over the network yet.
	door.checked(t, registry, 2)
	if door.asked.Load() != 0 {
		t.Fatal("asked a Mac that shows no network")
	}

	door.allowNetwork(t)
	// A check alone, without a kick, so that only the new route can start the look.
	door.suspect <- struct{}{}
	eventually(t, func() bool {
		rows, _ := registry.List()
		return rows[0].Route == "lan"
	})
	row := waitForRow(t, registry, "connected", "")
	if *row.Endpoint != *before.Endpoint || door.asked.Load() != 1 {
		t.Fatalf("row: %+v, asked %d times", row, door.asked.Load())
	}
	_, reader := openRemoteStream(t, row)
	expectLine(t, reader, "remote\n")
	saved := savedIn(t, dir)[0].Network
	if saved.Key != mac.key(t) || saved.Port != mac.port() || saved.Typed != "" ||
		!slices.Equal(saved.Addresses, []hostapi.NetworkAddress{address("127.0.0.1", "lan")}) {
		t.Fatalf("saved: %+v", saved)
	}
	if loadKeys(filepath.Join(dir, keysName))[testRemoteInstallation] == "" {
		t.Fatal("no secret saved")
	}
}

// A secret is refused when connecting, and SSH wins.
func TestRemoteServersDropARefusedRouteWhenConnecting(t *testing.T) {
	t.Parallel()
	for name, secret := range map[string]string{"refused": "an old secret", "missing": ""} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			mac := newTestMac(t)
			saved, _ := mac.pair(t)
			saved.ProfileID = testRemoteProfileID
			dir := savedDirect(t, saved, secret)
			registry := newSSHDoor(mac).registry(t, dir)
			onlySSH(t, registry, dir)
		})
	}
}

// Removed on the other Mac while SSH is in use, and so found by a look. It does not come back.
func TestRemoteServersDropARefusedRouteFoundByALook(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	saved.ProfileID = testRemoteProfileID
	mac.relay.refuse()
	door := newSSHDoor(mac)
	door.allowNetwork(t)
	dir := savedDirect(t, saved, secret)
	registry := door.registry(t, dir)
	waitForRow(t, registry, "connected", "")
	door.checked(t, registry, 1)
	if savedIn(t, dir)[0].Network == nil {
		t.Fatal("dropped a route that only failed to answer")
	}

	if err := mac.server.RemoveDevice(testViewer.ID); err != nil {
		t.Fatal(err)
	}
	mac.relay.accept()
	kickUntil(t, registry, func() bool { return door.asked.Load() > 0 })
	door.checked(t, registry, 3)
	if got := door.asked.Load(); got != 1 {
		t.Fatalf("asked %d times on one link", got)
	}
	onlySSH(t, registry, dir)
}

func TestRemoteServersKeepARefusedRouteWithoutSSH(t *testing.T) {
	t.Parallel()
	dials := &fakeDials{}
	dials.answer = func(_ context.Context, host string) (*Link, Failure) {
		if host == "100.64.0.1" {
			return fakeNetworkLink("vpn", testRemoteInstallation, func() {}), Failure{}
		}
		return nil, Failure{"not_paired", "connect"}
	}
	dir := savedRoutes(t, false)
	registry := newRegistry(dir, testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure, func(r *Registry) { r.timing.vpnAfter = time.Millisecond })
	t.Cleanup(registry.Close)
	waitForRow(t, registry, "connected", "")

	// Two looks, so that the monitor has dealt with the first.
	for range 2 {
		dialled := len(dials.seen())
		kickUntil(t, registry, func() bool { return len(dials.seen()) >= dialled+2 })
	}
	if savedIn(t, dir)[0].Network == nil || len(loadKeys(filepath.Join(dir, keysName))) != 1 {
		t.Fatalf("saved: %+v", savedIn(t, dir))
	}
}

func TestRemoteServersIgnoreALateRefusalOfAnOldSecret(t *testing.T) {
	t.Parallel()
	network := testSavedNetwork()
	dir := savedDirect(t, SavedServer{
		ID: testRowID, ProfileID: testRemoteProfileID, DisplayName: "Mini",
		InstallationID: testRemoteInstallation, Network: network,
	}, "old")
	var waiting, checks atomic.Int32
	answer := make(chan struct{})
	release := sync.OnceFunc(func() { close(answer) })
	registry := profileRegistry(t, dir, func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
		link := fakeSSHLink(testRemoteInstallation, func() {})
		info := link.Info
		link.probe = func(context.Context) (Probe, string) {
			checks.Add(1)
			return info, ""
		}
		return link, Failure{}
	}, func(r *Registry) {
		r.dial = func(ctx context.Context, _, secret, _ string, _ uint16, host string, _ time.Duration) (*Link, Failure) {
			if secret != "old" {
				return refuse(ctx, host)
			}
			waiting.Add(1)
			<-answer
			return nil, Failure{"not_paired", "connect"}
		}
	})
	// Runs before the registry closes, which waits for the tries.
	t.Cleanup(release)
	// The two local addresses. The VPN one waits for them.
	eventually(t, func() bool { return waiting.Load() == 2 })

	// Paired again with a code while the old tries have not answered.
	registry.savePaired(t.Context(), testRemoteInstallation, "new", network, "", nil, Failure{})
	release()
	waitForRow(t, registry, "connected", "")
	kickUntil(t, registry, func() bool { return checks.Load() > 0 })
	if savedIn(t, dir)[0].Network == nil || loadKeys(filepath.Join(dir, keysName))[testRemoteInstallation] != "new" {
		t.Fatalf("dropped the new pairing: %+v", savedIn(t, dir))
	}
}
