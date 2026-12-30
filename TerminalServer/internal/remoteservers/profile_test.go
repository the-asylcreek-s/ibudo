package remoteservers

import (
	"context"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-terminal-server/internal/sshprofile"
)

const (
	otherProfileID = "E644173E-436D-4202-AC5B-12314CBD29E4"
	testRowID      = "1E21EFD0-BB80-49F4-998A-C24B4CCE2179"
)

// namedProfile gives each profile a label of its own.
func namedProfile(_ context.Context, id string) (sshprofile.Profile, string) {
	return sshprofile.Profile{ID: id, DisplayName: "label " + id[:1], Address: id[:1] + ".test"}, ""
}

// sshLinks connects to the Mac with installation and counts the links it made and closed.
type sshLinks struct {
	installation atomic.Pointer[string]
	made, closed atomic.Int32
	profile      atomic.Pointer[string] // of the last link
}

func (s *sshLinks) connect(_ context.Context, profile sshprofile.Profile, _ string) (*Link, Failure) {
	s.made.Add(1)
	s.profile.Store(&profile.ID)
	installation := testRemoteInstallation
	if other := s.installation.Load(); other != nil {
		installation = *other
	}
	link := fakeSSHLink(installation, func() { s.closed.Add(1) })
	link.SocketPath = "/tmp/fake-" + profile.ID[:1]
	return link, Failure{}
}

func profileRegistry(t *testing.T, dir string, connect remoteServerConnect, configure ...func(*Registry)) *Registry {
	t.Helper()
	registry := newRegistry(dir, testViewer.ID, func() uint64 { return 0 }, nil, namedProfile, connect, func() bool { return true }, configure...)
	t.Cleanup(registry.Close)
	return registry
}

func TestRemoteServersSetProfileOverTheNetwork(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	saved.ProfileID = testRemoteProfileID
	dir := savedDirect(t, saved, secret)
	ssh := &sshLinks{}
	registry := profileRegistry(t, dir, ssh.connect)
	before := waitForRow(t, registry, "connected", "")
	app, reader := openRemoteStream(t, before)
	expectLine(t, reader, "remote\n")
	// The old profile did not work.
	registry.mu.Lock()
	registry.entries[0].unreachable["ssh"] = true
	registry.mu.Unlock()

	if failure := registry.SetProfile(t.Context(), strings.ToLower(saved.ID), strings.ToLower(otherProfileID)); failure.Code != "" {
		t.Fatal(failure)
	}
	row := waitForRow(t, registry, "connected", "")
	if row.ProfileID != otherProfileID || row.ProfileLabel != "label E" || row.Target != "E.test" || row.Route != "lan" ||
		*row.Endpoint != *before.Endpoint || ssh.closed.Load() != 1 {
		t.Fatalf("row: %+v, %d closed", row, ssh.closed.Load())
	}
	if last := row.Routes[len(row.Routes)-1]; last != (RouteState{Kind: "ssh", Status: "ready"}) {
		t.Fatalf("SSH route: %+v", last)
	}
	if rows := savedIn(t, dir); rows[0].ProfileID != otherProfileID || rows[0].Network == nil {
		t.Fatalf("saved: %+v", rows)
	}
	echo(t, app, reader, "untouched")

	// The server's own next report keeps the new label.
	mac.relay.refuse()
	reachFor(t, row)
	if lost := waitForRow(t, registry, "offline", ""); lost.ProfileLabel != "label E" {
		t.Fatalf("after the network was lost: %+v", lost)
	}
}

func TestRemoteServersSetProfileOverSSH(t *testing.T) {
	t.Parallel()
	dir, saved := savedTestRemote(t)
	ssh := &sshLinks{}
	registry := profileRegistry(t, dir, ssh.connect)
	waitForRow(t, registry, "connected", "")

	if failure := registry.SetProfile(t.Context(), saved.ID, otherProfileID); failure.Code != "" {
		t.Fatal(failure)
	}
	// The link that proved the profile is the one in use, and the old one goes.
	eventually(t, func() bool { return ssh.closed.Load() == 1 })
	row := waitForRow(t, registry, "connected", "")
	if row.ProfileLabel != "label E" || row.Endpoint.SocketPath != "/tmp/fake-E" || row.Route != "ssh" || ssh.made.Load() != 2 {
		t.Fatalf("row: %+v, %d links", row, ssh.made.Load())
	}
}

func TestRemoteServersSetProfileRefuses(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	first := SavedServer{ID: testRowID, ProfileID: testRemoteProfileID, DisplayName: "Mini", InstallationID: testRemoteInstallation, Disabled: true}
	second := SavedServer{ID: "2E21EFD0-BB80-49F4-998A-C24B4CCE2179", ProfileID: otherProfileID, DisplayName: "Studio", InstallationID: testRemoteEpoch, Disabled: true}
	if err := Save(filepath.Join(dir, "remote-servers.json"), []SavedServer{first, second}); err != nil {
		t.Fatal(err)
	}
	ssh := &sshLinks{}
	registry := profileRegistry(t, dir, ssh.connect)
	for name, fixture := range map[string]struct {
		id, profile string
		want        Failure
	}{
		"unknown server":        {"3E21EFD0-BB80-49F4-998A-C24B4CCE2179", otherProfileID, Failure{Code: "registry_unavailable"}},
		"the profile it has":    {first.ID, first.ProfileID, Failure{}},
		"another row's profile": {first.ID, second.ProfileID, Failure{"duplicate_server", "connect"}},
	} {
		if got := registry.SetProfile(t.Context(), fixture.id, fixture.profile); got != fixture.want {
			t.Errorf("%s: %+v, want %+v", name, got, fixture.want)
		}
	}
	if ssh.made.Load() != 0 {
		t.Fatalf("connected %d times", ssh.made.Load())
	}

	another := strings.Repeat("3", 32)
	ssh.installation.Store(&another)
	const third = "F644173E-436D-4202-AC5B-12314CBD29E4"
	if got := registry.SetProfile(t.Context(), first.ID, third); got != (Failure{"identity_mismatch", "checkVersion"}) {
		t.Fatalf("a different Mac: %+v", got)
	}
	if rows := savedIn(t, dir); !slices.Equal(rows, []SavedServer{first, second}) || ssh.closed.Load() != 1 {
		t.Fatalf("saved: %+v, %d closed", rows, ssh.closed.Load())
	}
}

func TestRemoteServersRemoveTheLastProfileRoute(t *testing.T) {
	t.Parallel()
	dir, saved := savedTestRemote(t)
	registry := profileRegistry(t, dir, (&sshLinks{}).connect)
	if got := registry.RemoveProfile(t.Context(), saved.ID); got != (Failure{Code: "last_route"}) {
		t.Fatalf("remove: %+v", got)
	}
	if rows := savedIn(t, dir); rows[0].ProfileID != saved.ProfileID {
		t.Fatalf("saved: %+v", rows)
	}
}

func TestRemoteServersRemoveProfileOverTheNetwork(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	saved.ProfileID = testRemoteProfileID
	dir := savedDirect(t, saved, secret)
	registry := profileRegistry(t, dir, (&sshLinks{}).connect, func(r *Registry) { r.timing.sshAfter = time.Hour })
	before := waitForRow(t, registry, "connected", "")
	app, reader := openRemoteStream(t, before)
	expectLine(t, reader, "remote\n")

	if failure := registry.RemoveProfile(t.Context(), saved.ID); failure.Code != "" {
		t.Fatal(failure)
	}
	row := waitForRow(t, registry, "connected", "")
	if row.ProfileID != "" || row.ProfileLabel != "" || row.Target != "" || *row.Endpoint != *before.Endpoint {
		t.Fatalf("row: %+v", row)
	}
	if rows := savedIn(t, dir); rows[0].ProfileID != "" || rows[0].Network == nil {
		t.Fatalf("saved: %+v", rows)
	}
	echo(t, app, reader, "untouched")

	mac.relay.refuse()
	reachFor(t, row)
	waitForRow(t, registry, "offline", "")
	mac.relay.accept()
	kickUntil(t, registry, func() bool {
		rows, _ := registry.List()
		return rows[0].Status == "connected"
	})
	if again := waitForRow(t, registry, "connected", ""); again.ProfileLabel != "" || again.Target != "" {
		t.Fatalf("after connecting again: %+v", again)
	}
}

func TestRemoteServersRemoveProfileOverSSH(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	saved.ProfileID = testRemoteProfileID
	mac.relay.refuse()
	dir := savedDirect(t, saved, secret)
	ssh := &sshLinks{}
	registry := profileRegistry(t, dir, ssh.connect)
	before := waitForRow(t, registry, "connected", "")

	if got := registry.RemoveProfile(t.Context(), saved.ID); got != (Failure{"network_unreachable", "connect"}) {
		t.Fatalf("with nothing answering: %+v", got)
	}
	row := waitForRow(t, registry, "connected", "")
	if rows := savedIn(t, dir); rows[0].ProfileID != testRemoteProfileID || *row.Endpoint != *before.Endpoint || ssh.closed.Load() != 0 {
		t.Fatalf("changed: %+v, %+v", rows, row)
	}

	mac.relay.accept()
	if failure := registry.RemoveProfile(t.Context(), saved.ID); failure.Code != "" {
		t.Fatal(failure)
	}
	eventually(t, func() bool { return ssh.closed.Load() == 1 })
	row = waitForRow(t, registry, "connected", "")
	if row.Route != "lan" || row.ProfileID != "" || row.ProfileLabel != "" || savedIn(t, dir)[0].ProfileID != "" {
		t.Fatalf("row: %+v", row)
	}
	_, reader := openRemoteStream(t, row)
	expectLine(t, reader, "remote\n")
}

func TestRemoteServersRemoveProfileWhileConnecting(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	saved.ProfileID = testRemoteProfileID
	mac.relay.refuse()
	var trying atomic.Int32
	cancelled := make(chan struct{})
	registry := profileRegistry(t, savedDirect(t, saved, secret), func(ctx context.Context, _ sshprofile.Profile, _ string) (*Link, Failure) {
		trying.Add(1)
		<-ctx.Done()
		close(cancelled)
		// Passes all the same, as a try that was about to succeed does.
		return fakeSSHLink(testRemoteInstallation, func() {}), Failure{}
	})
	eventually(t, func() bool { return trying.Load() == 1 })
	mac.relay.accept()

	if failure := registry.RemoveProfile(t.Context(), saved.ID); failure.Code != "" {
		t.Fatal(failure)
	}
	<-cancelled
	if row := waitForRow(t, registry, "connected", ""); row.Route != "lan" || row.ProfileID != "" {
		t.Fatalf("row: %+v", row)
	}
}
