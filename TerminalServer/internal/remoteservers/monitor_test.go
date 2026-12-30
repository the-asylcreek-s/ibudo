package remoteservers

import (
	"bufio"
	"context"
	"io"
	"net"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func echo(t *testing.T, app *net.UnixConn, reader *bufio.Reader, line string) {
	t.Helper()
	if _, err := io.WriteString(app, line+"\n"); err != nil {
		t.Fatal(err)
	}
	expectLine(t, reader, line+"\n")
}

// twoWays starts a registry that reaches a Mac on the local network through near, which refuses
// at first, and over a VPN through far.
func twoWays(t *testing.T) (mac *testMac, near, far *testRelay, registry *Registry, routeIs func(string) func() bool) {
	t.Helper()
	return twoWaysFrom(t, (*testRelay).refuse)
}

func twoWaysFrom(t *testing.T, begin func(near *testRelay)) (mac *testMac, near, far *testRelay, registry *Registry, routeIs func(string) func() bool) {
	t.Helper()
	mac = newTestMac(t)
	saved, secret := mac.pair(t)
	near, far = mac.relay, startTestRelay(t, net.JoinHostPort("127.0.0.1", strconv.Itoa(mac.server.Status().Port)))
	begin(near)
	var direct networkDial
	dials := &fakeDials{answer: func(ctx context.Context, host string) (*Link, Failure) {
		relay, route := near, "lan"
		switch host {
		case "10.0.0.1":
		case "100.64.0.1":
			relay, route = far, "vpn"
		default:
			return refuse(ctx, host)
		}
		_, text, _ := net.SplitHostPort(relay.address)
		port, _ := strconv.ParseUint(text, 10, 16)
		link, failure := direct(ctx, testViewer.ID, secret, saved.Network.Key, uint16(port), "127.0.0.1", directDialLimit)
		if link != nil {
			link.Route, link.host, link.reached = route, host, host
			if relay.brief.Load() {
				relay.refuse()
			}
		}
		return link, failure
	}}
	registry = newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, func(r *Registry) { direct = r.dial }, dials.configure, shortRace,
		func(r *Registry) { r.timing.slowVPN, r.timing.proven = r.timing.slowLAN, 0 })
	t.Cleanup(registry.Close)
	routeIs = func(want string) func() bool {
		return func() bool {
			rows, _ := registry.List()
			return rows[0].Status == "connected" && rows[0].Route == want
		}
	}
	return mac, near, far, registry, routeIs
}

// The local network goes as soon as it has been taken.
func TestRemoteServersLeaveAWayThatGoesAtOnce(t *testing.T) {
	t.Parallel()
	mac, _, _, registry, routeIs := twoWaysFrom(t, func(near *testRelay) { near.brief.Store(true) })
	eventually(t, routeIs("vpn"))
	openAttachStream(t, mac, waitForRow(t, registry, "connected", ""))
}

func TestRemoteServersMoveOnlyNewStreamsFromAWayThatRefusesThem(t *testing.T) {
	t.Parallel()
	mac, near, _, registry, routeIs := twoWays(t)
	eventually(t, routeIs("vpn"))
	near.accept()
	kickUntil(t, registry, routeIs("lan"))
	app, reader := openAttachStream(t, mac, waitForRow(t, registry, "connected", ""))
	// The stream, the sentinel and every ready channel.
	near.settle(t, 2*fewChannels+2, 2*manyChannels)

	near.shut()
	registry.Kick()
	eventually(t, routeIs("vpn"))
	openAttachStream(t, mac, waitForRow(t, registry, "connected", ""))
	echo(t, app, reader, "still open")
}

func TestRemoteServersMoveFromAVPNToTheLocalNetworkAndBack(t *testing.T) {
	t.Parallel()
	_, near, far, registry, routeIs := twoWays(t)

	eventually(t, routeIs("vpn"))
	before := waitForRow(t, registry, "connected", "")
	overVPN, vpnReader := openRemoteStream(t, before)
	expectLine(t, vpnReader, "remote\n")

	near.accept()
	kickUntil(t, registry, routeIs("lan"))
	row := waitForRow(t, registry, "connected", "")
	if *row.Endpoint != *before.Endpoint {
		t.Fatalf("the endpoint changed: %+v, %+v", before.Endpoint, row.Endpoint)
	}
	overLAN, lanReader := openRemoteStream(t, row)
	expectLine(t, lanReader, "remote\n")
	echo(t, overVPN, vpnReader, "still open")
	echo(t, overLAN, lanReader, "also")

	// Without the local network, only the streams on it end.
	near.refuse()
	eventually(t, func() bool {
		reachFor(t, row)
		return routeIs("vpn")()
	})
	if _, err := lanReader.ReadByte(); err == nil {
		t.Fatal("a stream outlived its route")
	}
	echo(t, overVPN, vpnReader, "without the local network")
	if now := waitForRow(t, registry, "connected", ""); *now.Endpoint != *before.Endpoint {
		t.Fatalf("the endpoint changed: %+v, %+v", before.Endpoint, now.Endpoint)
	}

	near.accept()
	kickUntil(t, registry, routeIs("lan"))
	overLAN, lanReader = openRemoteStream(t, row)
	expectLine(t, lanReader, "remote\n")

	// Only the older stream goes with the VPN.
	far.refuse()
	if _, err := vpnReader.ReadByte(); err == nil {
		t.Fatal("the older stream moved")
	}
	echo(t, overLAN, lanReader, "on the local network")
}

func TestRemoteServersLookForTheSameServerOnTheLocalNetwork(t *testing.T) {
	t.Parallel()
	current := Probe{InstallationID: testRemoteInstallation, Epoch: testRemoteEpoch}
	var mu sync.Mutex
	var closed []string
	made := func(route, epoch, name string) *Link {
		link := fakeNetworkLink(route, testRemoteInstallation, func() {
			mu.Lock()
			defer mu.Unlock()
			closed = append(closed, name)
		})
		link.Info.Epoch, link.host, link.reached = epoch, name, name
		return link
	}
	dials := &fakeDials{}
	dials.answer = func(_ context.Context, host string) (*Link, Failure) {
		switch host {
		case "10.0.0.1":
			// Another run of the server.
			return made("lan", strings.Repeat("f", 32), host), Failure{}
		case "studio.local":
			// A name that leads to the VPN after all.
			return made("vpn", testRemoteEpoch, host), Failure{}
		}
		return made("lan", testRemoteEpoch, host), Failure{}
	}
	saved := savedIn(t, savedRoutes(t))[0]
	saved.Network.Addresses = append(saved.Network.Addresses, address("studio.local", "lan"))
	registry := newRegistry(t.TempDir(), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure)
	t.Cleanup(registry.Close)
	entry := &remoteServerEntry{row: Row{SavedServer: saved}, avoided: map[string]time.Time{}, unreachable: map[string]int{}}

	best := registry.look(t.Context(), entry, current)
	if best == nil || best.host != "mini.local" {
		t.Fatalf("best = %+v", best)
	}
	slices.Sort(closed)
	if want := []string{"10.0.0.1", "studio.local"}; !slices.Equal(closed, want) {
		t.Fatalf("closed %q, want %q", closed, want)
	}
	seen := dials.seen()
	slices.Sort(seen)
	if want := []string{"10.0.0.1", "mini.local", "studio.local"}; !slices.Equal(seen, want) {
		t.Fatalf("dialled %q, want %q", seen, want)
	}

	registry.networkUp = func() bool { return false }
	registry.avoid(entry, &Link{host: "mini.local", reached: "10.0.0.1"})
	if len(entry.avoided) != 0 {
		t.Fatal("blamed an address for this Mac's own lost network")
	}
	registry.networkUp = func() bool { return true }
	registry.avoid(entry, &Link{host: "mini.local", reached: "10.0.0.1"})
	if registry.look(t.Context(), entry, current) != nil || len(dials.seen()) != len(seen)+1 {
		t.Fatalf("tried an avoided address: %q", dials.seen()[len(seen):])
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
				down.Store(true)
				failures.Add(1)
				return Probe{}, "connection_lost"
			}
			return info, ""
		}
		return made, Failure{}
	}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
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
	if !registry.avoiding(registry.entries[0], "10.0.0.1") {
		t.Fatal("did not avoid the failing address")
	}
	// With nothing else left, it is tried after all.
	lanFails.Store(false)
	lanDown.Store(false)
	vpnDown.Store(true)
	kickUntil(t, registry, routeIs("lan"))

	// Retry gives it another chance too, and so does turning the server off and on.
	vpnDown.Store(false)
	rows, _ := registry.List()
	for name, again := range map[string]func() string{
		"retry": func() string { return registry.Retry(rows[0].ID) },
		"off and on": func() string {
			return registry.SetEnabled(rows[0].ID, false) + registry.SetEnabled(rows[0].ID, true)
		},
	} {
		lanFails.Store(true)
		kickUntil(t, registry, routeIs("vpn"))
		lanFails.Store(false)
		lanDown.Store(false)
		if code := again(); code != "" {
			t.Fatal(name, code)
		}
		eventually(t, routeIs("lan"))
	}
}

func TestRemoteServersDoNotBlameAnAddressForARestart(t *testing.T) {
	t.Parallel()
	var current atomic.Pointer[string]
	first, second := testRemoteEpoch, strings.Repeat("e", 32)
	current.Store(&first)
	dials := &fakeDials{answer: func(ctx context.Context, host string) (*Link, Failure) {
		route := "lan"
		switch host {
		case "100.64.0.1":
			route = "vpn"
		case "100.64.0.9", "mini.local":
			return refuse(ctx, host)
		}
		made := fakeNetworkLink(route, testRemoteInstallation, func() {})
		made.Info.Epoch, made.host, made.reached = *current.Load(), host, host
		info := made.Info
		made.probe = func(context.Context) (Probe, string) {
			if info.Epoch != *current.Load() {
				return Probe{}, "connection_lost"
			}
			return info, ""
		}
		return made, Failure{}
	}}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure,
		func(r *Registry) { r.timing.firstRetry = 10 * time.Millisecond })
	t.Cleanup(registry.Close)
	waitForRow(t, registry, "connected", "")

	current.Store(&second)
	kickUntil(t, registry, func() bool {
		rows, _ := registry.List()
		return rows[0].Route == "lan" && rows[0].Endpoint.Epoch == second
	})
}

func TestRemoteServersDoNotLookFromTheLocalNetwork(t *testing.T) {
	t.Parallel()
	var probes atomic.Int32
	dials := &fakeDials{answer: func(context.Context, string) (*Link, Failure) {
		link := fakeNetworkLink("lan", testRemoteInstallation, func() {})
		info := link.Info
		link.probe = func(context.Context) (Probe, string) { probes.Add(1); return info, "" }
		return link, Failure{}
	}}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure)
	t.Cleanup(registry.Close)
	waitForRow(t, registry, "connected", "")
	// Connecting dials both local addresses, and one of them may still be on its way.
	eventually(t, func() bool { return len(dials.seen()) == 2 })
	kickUntil(t, registry, func() bool { return probes.Load() > 3 })
	if seen := dials.seen(); len(seen) != 2 {
		t.Fatalf("dialled %q", seen)
	}
}

func TestRemoteServersLookAgainAfterAKickDuringALook(t *testing.T) {
	t.Parallel()
	var probes, looks atomic.Int32
	var connected atomic.Bool
	release := make(chan struct{})
	dials := &fakeDials{}
	dials.answer = func(ctx context.Context, host string) (*Link, Failure) {
		if host == "100.64.0.1" {
			link := fakeNetworkLink("vpn", testRemoteInstallation, func() {})
			info := link.Info
			link.probe = func(context.Context) (Probe, string) { probes.Add(1); return info, "" }
			return link, Failure{}
		}
		if connected.Load() && host == "10.0.0.1" {
			looks.Add(1)
			select {
			case <-release:
			case <-ctx.Done():
			}
		}
		return refuse(ctx, host)
	}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure)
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
		if host == "100.64.0.1" {
			return fakeNetworkLink("vpn", testRemoteInstallation, func() {}), Failure{}
		}
		if !connected.Load() || host != "10.0.0.1" {
			return refuse(ctx, host)
		}
		looking.Store(true)
		<-ctx.Done()
		return fakeNetworkLink("lan", testRemoteInstallation, func() { closed.Store(true) }), Failure{}
	}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure)
	t.Cleanup(registry.Close)
	waitForRow(t, registry, "connected", "")
	connected.Store(true)
	kickUntil(t, registry, looking.Load)

	registry.Close()
	if !closed.Load() {
		t.Fatal("the link a look found was left open")
	}
}

// A wake kicks before the network is back, and the new address kicks again.
func TestRemoteServersCheckAnewAfterAKickOnALateCheck(t *testing.T) {
	t.Parallel()
	var connected, back, ended atomic.Bool
	dials := &fakeDials{}
	dials.answer = func(ctx context.Context, host string) (*Link, Failure) {
		if host != "10.0.0.1" || connected.Load() && !back.Load() {
			return refuse(ctx, host)
		}
		link := fakeNetworkLink("lan", testRemoteInstallation, func() {})
		if !connected.Load() {
			link.rt.end = func() { ended.Store(true) }
			link.probe = func(ctx context.Context) (Probe, string) {
				// The sentinel answered just before the Mac slept.
				link.rt.answered.Store(!back.Load())
				<-ctx.Done()
				return Probe{}, "connection_lost"
			}
		}
		return link, Failure{}
	}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure, func(r *Registry) { r.timing.slowLAN = time.Millisecond })
	t.Cleanup(registry.Close)
	waitForRow(t, registry, "connected", "")
	connected.Store(true)

	registry.Kick()
	eventually(t, func() bool {
		rows, _ := registry.List()
		return slices.Contains(rows[0].Routes, RouteState{"vpn", "100.64.0.1", "unreachable"})
	})
	back.Store(true)
	registry.Kick()
	eventually(t, ended.Load)
	waitForRow(t, registry, "connected", "")
}

// A slow VPN whose sentinel is still answering when the local network comes back.
func TestRemoteServersKeepOpenStreamsWhenANearerAddressWins(t *testing.T) {
	t.Parallel()
	mac, near, far, registry, routeIs := twoWays(t)
	eventually(t, routeIs("vpn"))
	app, reader := openAttachStream(t, mac, waitForRow(t, registry, "connected", ""))
	far.settle(t, 2*fewChannels+2, 2*manyChannels)
	far.delay.Store(int64(60 * time.Millisecond))

	accepted := near.accepted.Load()
	registry.Kick()
	// The kick looks for the local network once, and then the late check is raced.
	eventually(t, func() bool { return near.accepted.Load() >= accepted+2 })
	near.accept()
	registry.Kick()
	eventually(t, routeIs("lan"))
	echo(t, app, reader, "still open")
}

// An interface that comes and goes must not keep a dead link connected.
func TestRemoteServersDoNotBeginAnUnansweredCheckAgain(t *testing.T) {
	t.Parallel()
	var connected atomic.Bool
	var probes atomic.Int32
	release := make(chan struct{})
	dials := &fakeDials{}
	dials.answer = func(ctx context.Context, host string) (*Link, Failure) {
		if host != "10.0.0.1" || connected.Load() {
			return refuse(ctx, host)
		}
		link := fakeNetworkLink("lan", testRemoteInstallation, func() {})
		link.probe = func(ctx context.Context) (Probe, string) {
			probes.Add(1)
			select {
			case <-release:
			case <-ctx.Done():
			}
			return Probe{}, "connection_lost"
		}
		return link, Failure{}
	}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure, func(r *Registry) { r.timing.slowLAN = time.Millisecond })
	t.Cleanup(registry.Close)
	waitForRow(t, registry, "connected", "")
	connected.Store(true)

	// Every kick on the late check dials again.
	dialed := len(dials.seen())
	kickUntil(t, registry, func() bool { return len(dials.seen()) > dialed+20 })
	if probes.Load() != 1 {
		t.Fatalf("%d checks", probes.Load())
	}
	close(release)
	// The link has ended, and the attempt after it failed too.
	waitForRow(t, registry, "offline", "network_unreachable")
}

// The network changes during a late check, and no address works yet. Data from before that can
// still let the check pass.
func TestRemoteServersCheckAgainWhenTheNetworkChangedDuringACheck(t *testing.T) {
	t.Parallel()
	var connected atomic.Bool
	var probes atomic.Int32
	release := make(chan struct{})
	dials := &fakeDials{}
	dials.answer = func(ctx context.Context, host string) (*Link, Failure) {
		if host != "10.0.0.1" || connected.Load() {
			return refuse(ctx, host)
		}
		link := fakeNetworkLink("lan", testRemoteInstallation, func() {})
		link.probe = func(ctx context.Context) (Probe, string) {
			if probes.Add(1) == 1 {
				<-release
			}
			return link.Info, ""
		}
		return link, Failure{}
	}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure, func(r *Registry) { r.timing.slowLAN = time.Millisecond })
	t.Cleanup(registry.Close)
	waitForRow(t, registry, "connected", "")
	connected.Store(true)

	registry.Kick()
	raced := len(dials.seen())
	eventually(t, func() bool { return len(dials.seen()) > raced })
	raced = len(dials.seen())
	kickUntil(t, registry, func() bool { return len(dials.seen()) > raced+8 })
	// No kick waits now, so only what the check remembers can start another.
	eventually(t, func() bool { return len(registry.entries[0].kick) == 0 })
	close(release)
	eventually(t, func() bool { return probes.Load() == 2 })
}

// The local network comes back during a late check over a VPN, which then passes.
func TestRemoteServersLookAfterAKickDuringALateCheck(t *testing.T) {
	t.Parallel()
	var home atomic.Bool
	var probes, tries atomic.Int32
	release := make(chan struct{})
	dials := &fakeDials{}
	dials.answer = func(ctx context.Context, host string) (*Link, Failure) {
		switch {
		case host == "100.64.0.1" && probes.Load() == 0:
			link := fakeNetworkLink("vpn", testRemoteInstallation, func() {})
			link.reached = host
			link.probe = func(context.Context) (Probe, string) {
				if probes.Add(1) == 1 {
					<-release
				}
				return link.Info, ""
			}
			return link, Failure{}
		case host == "10.0.0.1" && home.Load():
			if tries.Add(1) == 1 {
				<-ctx.Done() // the try of the race, which the check ends
				return nil, Failure{"network_unreachable", "connect"}
			}
			link := fakeNetworkLink("lan", testRemoteInstallation, func() {})
			link.reached = host
			return link, Failure{}
		}
		return refuse(ctx, host)
	}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure, func(r *Registry) { r.timing.slowVPN = time.Millisecond })
	t.Cleanup(registry.Close)
	waitForRow(t, registry, "connected", "")

	dialed := len(dials.seen())
	registry.Kick()
	// The look for the local network, and then the race.
	eventually(t, func() bool { return len(dials.seen()) >= dialed+3 })
	home.Store(true)
	kickUntil(t, registry, func() bool { return tries.Load() == 1 })
	close(release)
	eventually(t, func() bool {
		rows, _ := registry.List()
		return rows[0].Route == "lan"
	})
}

func TestRemoteServersCloseWhatARaceFindsTooLate(t *testing.T) {
	t.Parallel()
	var connected, racing, closed atomic.Bool
	dials := &fakeDials{}
	dials.answer = func(ctx context.Context, host string) (*Link, Failure) {
		if host != "10.0.0.1" {
			return refuse(ctx, host)
		}
		if !connected.Load() {
			link := fakeNetworkLink("lan", testRemoteInstallation, func() {})
			link.probe = func(context.Context) (Probe, string) { return Probe{}, "connection_lost" }
			return link, Failure{}
		}
		racing.Store(true)
		<-ctx.Done()
		return fakeNetworkLink("lan", testRemoteInstallation, func() { closed.Store(true) }), Failure{}
	}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure)
	t.Cleanup(registry.Close)
	waitForRow(t, registry, "connected", "")
	connected.Store(true)
	registry.Kick()
	eventually(t, racing.Load)

	registry.Close()
	if !closed.Load() {
		t.Fatal("the link a race found was left open")
	}
}

func TestRemoteServersCutAnEarlierWayThatDied(t *testing.T) {
	t.Parallel()
	mac, near, far, registry, routeIs := twoWays(t)
	eventually(t, routeIs("vpn"))
	earlier, earlierReader := openAttachStream(t, mac, waitForRow(t, registry, "connected", ""))
	near.accept()
	kickUntil(t, registry, routeIs("lan"))
	app, reader := openAttachStream(t, mac, waitForRow(t, registry, "connected", ""))

	far.mute()
	// Typing there asks for a check of the link, which asks the earlier way too.
	if _, err := io.WriteString(earlier, "typed\n"); err != nil {
		t.Fatal(err)
	}
	if _, err := earlierReader.ReadByte(); err != io.EOF {
		t.Fatalf("the stream on the earlier way: %v", err)
	}
	echo(t, app, reader, "still here")
}
