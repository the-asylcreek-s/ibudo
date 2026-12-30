package remoteservers

import (
	"bufio"
	"context"
	"io"
	"net"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-terminal-server/internal/sshprofile"
)

// sshStandIn is a served SSH link whose forward leads to a fixture that says "ssh".
func sshStandIn(t *testing.T) *Link {
	t.Helper()
	other := &testMac{reply: "ssh"}
	frames := goodRemoteProbeFrames()
	other.frames.Store(&frames)
	return sshStandInTo(t, other)
}

// sshStandInTo is sshStandIn with a fixture that the test can change.
func sshStandInTo(t *testing.T, other *testMac) *Link {
	t.Helper()
	listener, dir := frontTestListener(t)
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go func() {
				defer conn.Close()
				other.serve(conn)
			}()
		}
	}()
	rt := testRoute(dialUnix(listener.Addr().String()))
	socket := filepath.Join(dir, "s")
	f, err := startFront(socket, rt)
	if err != nil {
		// The registry's goroutine calls this, so the test cannot stop here.
		panic(err)
	}
	info, code := probeRemoteServer(t.Context(), rt.dial)
	if code != "" {
		t.Error(code)
	}
	return &Link{
		Info: info, SocketPath: socket, Exited: make(chan struct{}), front: f, Close: f.stop,
		probe: func(ctx context.Context) (Probe, string) {
			return probeLink(ctx, rt.dial, func() string { return "" }, &rt.typing.received, info)
		},
	}
}

func echo(t *testing.T, app *net.UnixConn, reader *bufio.Reader, line string) {
	t.Helper()
	if _, err := io.WriteString(app, line+"\n"); err != nil {
		t.Fatal(err)
	}
	expectLine(t, reader, line+"\n")
}

func TestRemoteServersMoveFromSSHToTheNetworkAndBack(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	saved.ProfileID = testRemoteProfileID
	mac.relay.refuse()
	registry := newRegistry(savedDirect(t, saved, secret), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile,
		func(context.Context, sshprofile.Profile, string) (*Link, Failure) { return sshStandIn(t), Failure{} },
		func() bool { return true },
		func(r *Registry) { r.timing.firstRetry, r.timing.proven = 10*time.Millisecond, 0 })
	t.Cleanup(registry.Close)

	before := waitForRow(t, registry, "connected", "")
	if before.Route != "ssh" {
		t.Fatalf("row: %+v", before)
	}
	overSSH, sshReader := openRemoteStream(t, before)
	expectLine(t, sshReader, "ssh\n")

	mac.relay.accept()
	kickUntil(t, registry, func() bool {
		rows, _ := registry.List()
		return rows[0].Route == "lan"
	})
	row := waitForRow(t, registry, "connected", "")
	if *row.Endpoint != *before.Endpoint {
		t.Fatalf("the endpoint changed: %+v, %+v", before.Endpoint, row.Endpoint)
	}
	overLAN, lanReader := openRemoteStream(t, row)
	expectLine(t, lanReader, "remote\n")
	echo(t, overSSH, sshReader, "still open")
	echo(t, overLAN, lanReader, "also")

	// The network goes: the link ends as before, and the next one is over SSH.
	mac.relay.refuse()
	eventually(t, func() bool {
		reachFor(t, row)
		rows, _ := registry.List()
		return rows[0].Route == "ssh"
	})
	for _, reader := range []*bufio.Reader{sshReader, lanReader} {
		if _, err := reader.ReadByte(); err == nil {
			t.Fatal("a stream outlived its link")
		}
	}
}

func TestRemoteServersLookForTheBestRouteNotTheFirst(t *testing.T) {
	t.Parallel()
	current := Probe{InstallationID: testRemoteInstallation, Epoch: testRemoteEpoch}
	var mu sync.Mutex
	var closed []string
	link := func(route, epoch, name string) *Link {
		made := fakeNetworkLink(route, testRemoteInstallation, func() {
			mu.Lock()
			defer mu.Unlock()
			closed = append(closed, name)
		})
		made.Info.Epoch, made.host, made.reached = epoch, name, name
		return made
	}
	answered := make(chan struct{})
	dials := &fakeDials{}
	dials.answer = func(_ context.Context, host string) (*Link, Failure) {
		switch host {
		case "100.64.0.1", "100.64.0.9":
			if host == "100.64.0.1" {
				defer close(answered)
			}
			return link("vpn", testRemoteEpoch, host), Failure{}
		}
		<-answered
		if host == "10.0.0.1" {
			// Another run of the server.
			return link("lan", strings.Repeat("f", 32), host), Failure{}
		}
		return link("lan", testRemoteEpoch, host), Failure{}
	}
	dir := savedRoutes(t, false)
	saved := savedIn(t, dir)[0]
	registry := newRegistry(t.TempDir(), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure)
	t.Cleanup(registry.Close)
	registry.secrets[testRemoteInstallation] = "secret"
	entry := &remoteServerEntry{row: Row{SavedServer: saved}, avoided: map[string]time.Time{}, unreachable: map[string]bool{}}

	best := registry.look(t.Context(), entry, current, "")
	if best == nil || best.host != "mini.local" {
		t.Fatalf("best = %+v", best)
	}
	slices.Sort(closed)
	if want := []string{"10.0.0.1", "100.64.0.1", "100.64.0.9"}; !slices.Equal(closed, want) {
		t.Fatalf("closed %q, want %q", closed, want)
	}

	// Only a better kind is tried, and nothing that is being avoided.
	dialled := len(dials.seen())
	if registry.look(t.Context(), entry, current, "lan") != nil || len(dials.seen()) != dialled {
		t.Fatalf("looked beyond the best kind: %q", dials.seen()[dialled:])
	}
	registry.avoid(entry, &Link{host: "mini.local", reached: "10.0.0.1"})
	if registry.look(t.Context(), entry, current, "vpn") != nil || len(dials.seen()) != dialled {
		t.Fatalf("tried an avoided address: %q", dials.seen()[dialled:])
	}
}

func TestRemoteServersLeaveAFlappingAddressAlone(t *testing.T) {
	t.Parallel()
	var lanFails, lanDown, vpnDown atomic.Bool
	var failures atomic.Int32
	dials := &fakeDials{}
	dials.answer = func(ctx context.Context, host string) (*Link, Failure) {
		route, reached, fails, down := "lan", "10.0.0.1", &lanFails, &lanDown
		switch host {
		case "100.64.0.1":
			route, reached, fails, down = "vpn", host, &vpnDown, &vpnDown
		case "100.64.0.9":
			return refuse(ctx, host)
		}
		if down.Load() {
			return refuse(ctx, host)
		}
		made := fakeNetworkLink(route, testRemoteInstallation, func() {})
		info := made.Info
		made.host, made.reached = host, reached
		made.probe = func(context.Context) (Probe, string) {
			if fails.Load() {
				failures.Add(1)
				return Probe{}, "connection_lost"
			}
			return info, ""
		}
		return made, Failure{}
	}
	registry := newRegistry(savedRoutes(t, false), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure,
		func(r *Registry) { r.timing.firstRetry = 10 * time.Millisecond })
	t.Cleanup(registry.Close)
	routeIs := func(want string) func() bool {
		return func() bool {
			rows, _ := registry.List()
			return rows[0].Route == want
		}
	}
	eventually(t, routeIs("lan"))

	lanFails.Store(true)
	kickUntil(t, registry, routeIs("vpn"))
	// The name leads to the same address.
	if got := failures.Load(); got != 1 {
		t.Fatalf("took the failing address %d times, want 1", got)
	}
	// With nothing else left, it is tried after all.
	lanFails.Store(false)
	vpnDown.Store(true)
	kickUntil(t, registry, routeIs("lan"))
}

func TestRemoteServersLookAgainAfterAKickDuringALook(t *testing.T) {
	t.Parallel()
	var probes, looks atomic.Int32
	var connected atomic.Bool
	release := make(chan struct{})
	dials := &fakeDials{}
	dials.answer = func(ctx context.Context, host string) (*Link, Failure) {
		if connected.Load() && host == "10.0.0.1" {
			looks.Add(1)
			select {
			case <-release:
			case <-ctx.Done():
			}
		}
		return refuse(ctx, host)
	}
	registry := newRegistry(savedRoutes(t, true), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile,
		func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
			link := fakeSSHLink(testRemoteInstallation, func() {})
			info := link.Info
			link.probe = func(context.Context) (Probe, string) { probes.Add(1); return info, "" }
			return link, Failure{}
		}, func() bool { return true }, dials.configure,
		func(r *Registry) { r.timing.vpnAfter, r.timing.sshAfter = time.Millisecond, time.Millisecond })
	t.Cleanup(registry.Close)
	waitForRow(t, registry, "connected", "")
	connected.Store(true)

	kickUntil(t, registry, func() bool { return looks.Load() == 1 })
	// The kick that began the look may still be probing. A second probe shows that another kick
	// was taken while the look is held.
	seen := probes.Load()
	kickUntil(t, registry, func() bool { return probes.Load() > seen+1 })
	if looks.Load() != 1 {
		t.Fatalf("%d looks at once", looks.Load())
	}
	close(release)
	eventually(t, func() bool { return looks.Load() == 2 })
}

func TestRemoteServersCloseWhatALookFindsTooLate(t *testing.T) {
	t.Parallel()
	var connected, looking, closed atomic.Bool
	dials := &fakeDials{}
	dials.answer = func(ctx context.Context, host string) (*Link, Failure) {
		if !connected.Load() || host != "10.0.0.1" {
			return refuse(ctx, host)
		}
		looking.Store(true)
		<-ctx.Done()
		return fakeNetworkLink("lan", testRemoteInstallation, func() { closed.Store(true) }), Failure{}
	}
	registry := newRegistry(savedRoutes(t, true), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile,
		func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
			return fakeSSHLink(testRemoteInstallation, func() {}), Failure{}
		}, func() bool { return true }, dials.configure,
		func(r *Registry) { r.timing.vpnAfter, r.timing.sshAfter = time.Millisecond, time.Millisecond })
	t.Cleanup(registry.Close)
	waitForRow(t, registry, "connected", "")
	connected.Store(true)
	kickUntil(t, registry, looking.Load)

	registry.Close()
	if !closed.Load() {
		t.Fatal("the link a look found was left open")
	}
}
