package remoteservers

import (
	"context"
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

// fakeNetworkLink stands for a network link that works and is never served.
func fakeNetworkLink(route, installation string, closed func()) *Link {
	info := Probe{InstallationID: installation, Epoch: testRemoteEpoch}
	return &Link{
		Info: info, SocketPath: "/tmp/fake", Route: route,
		probe: func(context.Context) (Probe, string) { return info, "" }, Close: closed,
	}
}

func refuse(context.Context, string) (*Link, Failure) {
	return nil, Failure{"network_unreachable", "connect"}
}

// savedRoutes writes a row with every kind of address, and a secret.
func savedRoutes(t *testing.T, profile bool) string {
	t.Helper()
	network := testSavedNetwork()
	network.Typed = "100.64.0.9"
	network.Addresses = []hostapi.NetworkAddress{address("10.0.0.1", "lan"), address("100.64.0.1", "vpn"), address("mini.local", "lan")}
	row := SavedServer{ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", DisplayName: "Mini", InstallationID: testRemoteInstallation, Network: network}
	if profile {
		row.ProfileID = testRemoteProfileID
	}
	return savedDirect(t, row, "secret")
}

func TestRemoteServersTryTheLocalNetworkThenVPNThenSSH(t *testing.T) {
	t.Parallel()
	dials := &fakeDials{answer: refuse}
	registry := newRegistry(savedRoutes(t, true), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile,
		func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
			dials.record("ssh")
			return fakeSSHLink(testRemoteInstallation, func() {}), Failure{}
		}, func() bool { return true }, dials.configure,
		// Each stage can then only start because the one before has failed.
		func(r *Registry) { r.timing.vpnAfter, r.timing.sshAfter = time.Hour, time.Hour })
	t.Cleanup(registry.Close)

	if row := waitForRow(t, registry, "connected", ""); row.Route != "ssh" {
		t.Fatalf("row: %+v", row)
	}
	got := dials.seen()
	if len(got) != 5 {
		t.Fatalf("dialled %q", got)
	}
	slices.Sort(got[:2])
	slices.Sort(got[2:4])
	if want := []string{"10.0.0.1", "mini.local", "100.64.0.1", "100.64.0.9", "ssh"}; !slices.Equal(got, want) {
		t.Fatalf("dialled %q, want %q", got, want)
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
	registry := newRegistry(savedRoutes(t, false), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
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
		ssh   string
		want  string
	}{
		{[]string{"network_unreachable", "host_key", "not_paired"}, "host_key", "not_paired"},
		{[]string{"identity_mismatch", remoteViewerVersionLower}, "", remoteViewerVersionLower},
		{[]string{"key_login_required", "identity_mismatch"}, "key_login_required", "identity_mismatch"},
		{[]string{"network_unreachable", "key_login_required"}, "key_login_required", "key_login_required"},
		{[]string{"public_address"}, "", "network_unreachable"},
		{nil, "", "network_unreachable"},
	} {
		if got := reason(fixture.codes, fixture.ssh); got != fixture.want {
			t.Errorf("reason(%q, %q) = %q, want %q", fixture.codes, fixture.ssh, got, fixture.want)
		}
	}
}

func TestRemoteServersNeverTurnOffAMacWithANetworkRoute(t *testing.T) {
	oldBudget := remoteReconnectBudget
	remoteReconnectBudget = time.Nanosecond
	t.Cleanup(func() { remoteReconnectBudget = oldBudget })

	dials := &fakeDials{answer: refuse}
	events := make(chan activity.Event, 1)
	registry := newRegistry(savedRoutes(t, true), testViewer.ID, func() uint64 { return 0 },
		func(event activity.Event) { events <- event }, testRemoteProfile,
		func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
			return nil, Failure{"ssh_failed", "connect"}
		}, func() bool { return true }, dials.configure)
	t.Cleanup(registry.Close)

	// Four network addresses in each round.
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
			hang := func(ctx context.Context) (*Link, Failure) {
				<-ctx.Done()
				cancelled.Add(1)
				return nil, Failure{"ssh_failed", "connect"}
			}
			dials := &fakeDials{answer: func(ctx context.Context, _ string) (*Link, Failure) { return hang(ctx) }}
			registry := newRegistry(savedRoutes(t, true), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile,
				func(ctx context.Context, _ sshprofile.Profile, _ string) (*Link, Failure) {
					dials.record("ssh")
					return hang(ctx)
				}, func() bool { return true }, dials.configure,
				func(r *Registry) { r.timing.vpnAfter, r.timing.sshAfter = time.Millisecond, time.Millisecond })
			t.Cleanup(registry.Close)
			eventually(t, func() bool { return len(dials.seen()) == 5 })

			if code := stop(registry, "1E21EFD0-BB80-49F4-998A-C24B4CCE2179"); code != "" {
				t.Fatal(code)
			}
			if cancelled.Load() != 5 {
				t.Fatalf("returned with %d of 5 tries ended", cancelled.Load())
			}
		})
	}
}
