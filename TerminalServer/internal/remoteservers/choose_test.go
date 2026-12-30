package remoteservers

import (
	"context"
	"errors"
	"io"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
)

func failing(code string) attempt {
	return func(context.Context) (*Link, Failure) { return nil, Failure{code, "connect"} }
}

func TestRaceStartsALaterStageOnceNothingRuns(t *testing.T) {
	t.Parallel()
	var workers sync.WaitGroup
	want := &Link{}
	link, codes := race(t.Context(), &workers,
		stage{tries: []attempt{failing("first")}},
		stage{after: time.Hour},
		stage{after: time.Hour, tries: []attempt{failing("second")}},
		stage{after: time.Hour, tries: []attempt{func(context.Context) (*Link, Failure) { return want, Failure{} }}})
	if link != want || !slices.Equal(codes, []string{"first", "second"}) {
		t.Fatalf("race = %p, %q", link, codes)
	}
	workers.Wait()
}

func TestRaceDoesNotWaitForATryThatHangs(t *testing.T) {
	t.Parallel()
	var workers sync.WaitGroup
	var closed atomic.Bool
	won := make(chan struct{})
	want := &Link{}
	link, _ := race(t.Context(), &workers,
		// Passes once it is cancelled, as a try that was about to succeed does.
		stage{tries: []attempt{func(ctx context.Context) (*Link, Failure) {
			<-ctx.Done()
			<-won
			return &Link{Close: func() { closed.Store(true) }}, Failure{}
		}}},
		stage{after: time.Millisecond, tries: []attempt{func(context.Context) (*Link, Failure) { return want, Failure{} }}})
	if link != want {
		t.Fatalf("race = %p", link)
	}
	close(won)
	workers.Wait()
	if !closed.Load() {
		t.Fatal("the loser was not closed")
	}
}

// fakeDials replaces dialling. It answers each address by what answer returns for it.
type fakeDials struct {
	mu     sync.Mutex
	dialed []string
	answer func(ctx context.Context, host string) (*Link, Failure)
}

func (d *fakeDials) configure(r *Registry) {
	r.dial = func(ctx context.Context, _, _, _ string, _ uint16, host string, _ time.Duration) (*Link, Failure) {
		d.record(host)
		return d.answer(ctx, host)
	}
}

func (d *fakeDials) record(host string) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.dialed = append(d.dialed, host)
}

func (d *fakeDials) seen() []string {
	d.mu.Lock()
	defer d.mu.Unlock()
	return slices.Clone(d.dialed)
}

// fakeSentinel always answers.
type fakeSentinel struct{ aborted chan struct{} }

func (s fakeSentinel) Read([]byte) (int, error) {
	<-s.aborted
	return 0, io.EOF
}
func (s fakeSentinel) Ping(context.Context) error { return nil }
func (s fakeSentinel) Abort() {
	select {
	case s.aborted <- struct{}{}:
	default:
	}
}

// fakeNetworkLink stands for a network link that works but carries no streams.
func fakeNetworkLink(route, installation string, closed func()) *Link {
	info := Probe{InstallationID: installation, Epoch: testRemoteEpoch}
	rt := testRoute(func(context.Context) (channelConn, error) { return nil, errors.New("no streams") })
	rt.sentinel = newSentinel(fakeSentinel{make(chan struct{}, 1)})
	return &Link{
		Info: info, Route: route, rt: rt,
		probe: func(context.Context) (Probe, string) { return info, "" }, Close: closed,
	}
}

func refuse(context.Context, string) (*Link, Failure) {
	return nil, Failure{"network_unreachable", "connect"}
}

// savedRoutes writes a row with every kind of address, and a secret.
func savedRoutes(t *testing.T) string {
	t.Helper()
	network := testSavedNetwork()
	network.Typed = "100.64.0.9"
	network.Addresses = []hostapi.NetworkAddress{address("10.0.0.1", "lan"), address("100.64.0.1", "vpn"), address("mini.local", "lan")}
	return savedDirect(t, SavedServer{
		ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", DisplayName: "Mini", InstallationID: testRemoteInstallation, Network: network,
	}, "secret")
}

func TestRemoteServersTryTheLocalNetworkThenVPN(t *testing.T) {
	t.Parallel()
	dials := &fakeDials{answer: refuse}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure,
		// VPN can then only start because the local network has failed.
		func(r *Registry) { r.timing.vpnAfter = time.Hour })
	t.Cleanup(registry.Close)

	waitForRow(t, registry, "offline", "network_unreachable")
	got := dials.seen()
	if len(got) != 4 {
		t.Fatalf("dialled %q", got)
	}
	slices.Sort(got[:2])
	slices.Sort(got[2:])
	if want := []string{"10.0.0.1", "mini.local", "100.64.0.1", "100.64.0.9"}; !slices.Equal(got, want) {
		t.Fatalf("dialled %q, want %q", got, want)
	}
}

func TestRemoteServersTreatAHomeAddressBehindAVPNAsVPN(t *testing.T) {
	t.Parallel()
	const home = "10.0.0.1"
	var mu sync.Mutex
	limits := map[string]time.Duration{}
	dials := &fakeDials{answer: func(ctx context.Context, host string) (*Link, Failure) {
		if host != home {
			return refuse(ctx, host)
		}
		link := fakeNetworkLink("vpn", testRemoteInstallation, func() {})
		link.reached = home
		return link, Failure{}
	}}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure, func(r *Registry) {
			r.tunnelled = func(address string) bool { return address == home }
			dial := r.dial
			r.dial = func(ctx context.Context, id, secret, key string, port uint16, host string, limit time.Duration) (*Link, Failure) {
				mu.Lock()
				limits[host] = limit
				mu.Unlock()
				return dial(ctx, id, secret, key, port, host, limit)
			}
		})
	t.Cleanup(registry.Close)

	row := waitForRow(t, registry, "connected", "")
	if row.Route != "vpn" || !slices.Contains(row.Routes, RouteState{"vpn", home, "in_use"}) {
		t.Fatalf("row: %+v", row)
	}
	mu.Lock()
	if limits["mini.local"] != directDialLimit || limits[home] != vpnLimit {
		t.Errorf("limits: %v", limits)
	}
	mu.Unlock()
	// It looks for the local network, but not at an address the VPN carries.
	dialled := func(host string) (count int) {
		for _, seen := range dials.seen() {
			if seen == host {
				count++
			}
		}
		return count
	}
	kickUntil(t, registry, func() bool { return dialled("mini.local") >= 3 })
	if count := dialled(home); count != 1 {
		t.Fatalf("dialled the home address %d times", count)
	}
}

func TestRemoteServersTakeTheFirstAddressThatReachesThisMac(t *testing.T) {
	t.Parallel()
	var closed atomic.Int32
	answered := make(chan struct{})
	dials := &fakeDials{}
	dials.answer = func(ctx context.Context, host string) (*Link, Failure) {
		switch host {
		case "10.0.0.1":
			defer close(answered)
			return fakeNetworkLink("lan", strings.Repeat("3", 32), func() { closed.Add(1) }), Failure{}
		case "100.64.0.1":
			return fakeNetworkLink("vpn", testRemoteInstallation, func() {}), Failure{}
		}
		<-ctx.Done()
		return refuse(ctx, host)
	}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure, func(r *Registry) { r.timing.vpnAfter = time.Millisecond })
	t.Cleanup(registry.Close)

	if row := waitForRow(t, registry, "connected", ""); row.Route != "vpn" {
		t.Fatalf("row: %+v", row)
	}
	<-answered
	eventually(t, func() bool { return closed.Load() == 1 })
}

func TestReasonNamesWhatTheUserCanActOn(t *testing.T) {
	t.Parallel()
	for _, fixture := range []struct {
		codes []string
		want  string
	}{
		{[]string{"network_unreachable", remoteServerVersionLower, "not_paired"}, "not_paired"},
		{[]string{"identity_mismatch", remoteViewerVersionLower}, remoteViewerVersionLower},
		{[]string{"network_unreachable", "identity_mismatch"}, "identity_mismatch"},
		{[]string{"network_silent", "identity_mismatch"}, "identity_mismatch"},
		{[]string{"network_refused", "network_silent"}, "network_silent"},
		{[]string{"not_ibudo", "network_refused"}, "network_refused"},
		{[]string{"name_not_found", "network_unreachable", "not_ibudo"}, "not_ibudo"},
		{[]string{"name_not_found", "name_not_found"}, "name_not_found"},
		{[]string{"name_not_found", "network_unreachable"}, "network_unreachable"},
		{[]string{"public_address"}, "network_unreachable"},
		{nil, "network_unreachable"},
	} {
		if got := reason(fixture.codes); got != fixture.want {
			t.Errorf("reason(%q) = %q, want %q", fixture.codes, got, fixture.want)
		}
	}
}

func TestRemoteServersNeverTurnOffAMacAddedWithACode(t *testing.T) {
	t.Parallel()
	dials := &fakeDials{answer: refuse}
	events := make(chan activity.Event, 1)
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 },
		func(event activity.Event) { events <- event }, testRemoteProfile, nil,
		func() bool { return true }, dials.configure, shortBudget(time.Nanosecond))
	t.Cleanup(registry.Close)

	// Four addresses in each round.
	kickUntil(t, registry, func() bool { return len(dials.seen()) >= 12 })
	select {
	case event := <-events:
		t.Fatalf("gave up: %+v", event)
	default:
	}
	if rows, _ := registry.List(); rows[0].Disabled || rows[0].Status == "off" {
		t.Fatalf("row: %+v", rows[0])
	}
}

func TestRemoteServersStopInTheMiddleOfADial(t *testing.T) {
	t.Parallel()
	for name, stop := range map[string]func(*Registry, string) string{
		"removed":    func(r *Registry, id string) string { return r.Remove(id) },
		"turned off": func(r *Registry, id string) string { return r.SetEnabled(id, false) },
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			var cancelled atomic.Int32
			dials := &fakeDials{answer: func(ctx context.Context, host string) (*Link, Failure) {
				<-ctx.Done()
				cancelled.Add(1)
				return refuse(ctx, host)
			}}
			registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
				func() bool { return true }, dials.configure, func(r *Registry) { r.timing.vpnAfter = time.Millisecond })
			t.Cleanup(registry.Close)
			eventually(t, func() bool { return len(dials.seen()) == 4 })

			if code := stop(registry, "1E21EFD0-BB80-49F4-998A-C24B4CCE2179"); code != "" {
				t.Fatal(code)
			}
			if cancelled.Load() != 4 {
				t.Fatalf("returned with %d of 4 tries ended", cancelled.Load())
			}
		})
	}
}

// As when an attempt began before the network was back: it could run for 25 seconds.
func TestRemoteServersBeginAnAttemptAgainWhenKicked(t *testing.T) {
	t.Parallel()
	var back atomic.Bool
	hanging := make(chan struct{}, 8)
	dials := &fakeDials{}
	dials.answer = func(ctx context.Context, host string) (*Link, Failure) {
		if back.Load() {
			return fakeNetworkLink("lan", testRemoteInstallation, func() {}), Failure{}
		}
		hanging <- struct{}{}
		<-ctx.Done()
		return nil, Failure{"network_unreachable", "connect"}
	}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure,
		// Nothing new is tried while these hang.
		func(r *Registry) { r.timing.vpnAfter = time.Hour })
	t.Cleanup(registry.Close)
	<-hanging
	<-hanging // both local addresses
	back.Store(true)
	registry.Kick()
	waitForRow(t, registry, "connected", "")
}

// As with an interface that comes and goes, or while a VPN settles.
func TestRemoteServersConnectWhileTheNetworkKeepsChanging(t *testing.T) {
	t.Parallel()
	dials := &fakeDials{}
	dials.answer = func(ctx context.Context, host string) (*Link, Failure) {
		select {
		case <-time.After(100 * time.Millisecond):
			return fakeNetworkLink("lan", testRemoteInstallation, func() {}), Failure{}
		case <-ctx.Done():
			return nil, Failure{"network_unreachable", "connect"}
		}
	}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure)
	t.Cleanup(registry.Close)
	kickUntil(t, registry, func() bool {
		rows, _ := registry.List()
		return rows[0].Status == "connected"
	})
}

// After a long time offline the waits are long. A kick during an attempt that fails says that the
// next one can work.
func TestRemoteServersRetrySoonWhenKickedDuringAnAttempt(t *testing.T) {
	t.Parallel()
	hanging, release := make(chan struct{}, 16), make(chan struct{})
	var attempts atomic.Int32
	const long = 7 // the wait after so many attempts is 64 times the first
	dials := &fakeDials{}
	dials.answer = func(ctx context.Context, host string) (*Link, Failure) {
		if host == "10.0.0.1" && attempts.Add(1) == long {
			hanging <- struct{}{}
			<-release
		}
		if attempts.Load() > long+1 {
			return fakeNetworkLink("lan", testRemoteInstallation, func() {}), Failure{}
		}
		return refuse(ctx, host)
	}
	registry := newRegistry(savedRoutes(t), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, dials.configure, func(r *Registry) { r.timing.firstRetry = 10 * time.Millisecond })
	t.Cleanup(registry.Close)
	<-hanging
	registry.Kick()
	eventually(t, func() bool { return attempts.Load() == long+1 }) // the kick's own try, refused
	failed := time.Now()
	close(release)
	waitForRow(t, registry, "connected", "")
	if waited := time.Since(failed); waited > 500*time.Millisecond {
		t.Fatalf("waited %s", waited)
	}
}
