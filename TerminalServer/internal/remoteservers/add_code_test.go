package remoteservers

import (
	"context"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-terminal-server/internal/network"
	"ibudo-terminal-server/internal/sshprofile"
)

func codeRegistry(t *testing.T, dir string, connect remoteServerConnect) *Registry {
	t.Helper()
	registry := directRegistry(t, dir, connect)
	registry.self = testViewer
	return registry
}

func savedIn(t *testing.T, dir string) []SavedServer {
	t.Helper()
	rows, err := Load(filepath.Join(dir, "remote-servers.json"), testViewer.ID)
	if err != nil {
		t.Fatal(err)
	}
	return rows
}

func TestRemoteServersAddByCode(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	dir := t.TempDir()
	registry := codeRegistry(t, dir, nil)

	code := mac.code(t)
	wrong := "2" + code[1:]
	if wrong == code {
		wrong = "3" + code[1:]
	}
	if _, failure := registry.AddByCode(t.Context(), mac.relay.address, wrong, ""); failure != (Failure{"wrong_code", "pair"}) {
		t.Fatalf("wrong code: %+v", failure)
	}
	if rows, _ := registry.List(); len(rows) != 0 || len(savedIn(t, dir)) != 0 {
		t.Fatalf("saved after a wrong code: %+v", rows)
	}

	added, failure := registry.AddByCode(t.Context(), mac.relay.address, code, "")
	if failure.Code != "" || added.Status != "connected" || added.Route != "lan" || added.DisplayName != "fixture" ||
		added.Color != Palette[0] || added.InstallationID != testRemoteInstallation {
		t.Fatalf("add: %+v, %+v", added, failure)
	}
	_, reader := openRemoteStream(t, added)
	expectLine(t, reader, "remote\n")
	saved := savedIn(t, dir)
	if len(saved) != 1 || saved[0].ProfileID != "" || saved[0].Network.Typed != "127.0.0.1" ||
		len(saved[0].Network.Addresses) != 0 {
		t.Fatalf("saved: %+v", saved)
	}
	keys := filepath.Join(dir, keysName)
	info, err := os.Stat(keys)
	secret := loadKeys(keys)[testRemoteInstallation]
	if err != nil || info.Mode().Perm() != 0600 || secret == "" {
		t.Fatalf("keys file: %v, %v", info, err)
	}
	rows, _ := registry.List()
	if data, err := json.Marshal(rows); err != nil || strings.Contains(string(data), secret) {
		t.Fatalf("list: %s, %v", data, err)
	}

	// Removed on the other Mac, then added again.
	if err := mac.server.RemoveDevice(testViewer.ID); err != nil {
		t.Fatal(err)
	}
	reachFor(t, added)
	waitForRow(t, registry, "offline", "not_paired")
	again, failure := registry.AddByCode(t.Context(), mac.relay.address, mac.code(t), "ignored")
	if failure.Code != "" || again.ID != added.ID || again.DisplayName != "fixture" || again.Status != "connected" {
		t.Fatalf("add again: %+v, %+v", again, failure)
	}
	if rows, _ := registry.List(); len(rows) != 1 || loadKeys(keys)[testRemoteInstallation] == secret {
		t.Fatalf("after adding again: %+v", rows)
	}
}

func TestRemoteServersAddByCodeKeepsOneRowPerMac(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	existing := SavedServer{
		ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", ProfileID: testRemoteProfileID, DisplayName: "Studio",
		InstallationID: testRemoteInstallation, Color: "#2288AA", Disabled: true,
	}
	other := SavedServer{
		ID: "2E21EFD0-BB80-49F4-998A-C24B4CCE2179", ProfileID: "E644173E-436D-4202-AC5B-12314CBD29E4",
		DisplayName: "Other", InstallationID: strings.Repeat("3", 32), Disabled: true,
	}
	dir := t.TempDir()
	if err := Save(filepath.Join(dir, "remote-servers.json"), []SavedServer{existing, other}); err != nil {
		t.Fatal(err)
	}
	var sshCalls atomic.Int32
	registry := codeRegistry(t, dir, func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
		sshCalls.Add(1)
		return nil, Failure{"ssh_failed", "connect"}
	})

	row, failure := registry.AddByCode(t.Context(), mac.relay.address, mac.code(t), "Another name")
	if failure.Code != "" || row.ID != existing.ID || row.DisplayName != "Studio" || row.Color != "#2288AA" ||
		row.ProfileID != testRemoteProfileID || row.Disabled || row.Route != "lan" {
		t.Fatalf("add: %+v, %+v", row, failure)
	}
	saved := savedIn(t, dir)
	if len(saved) != 2 || saved[0].ID != existing.ID || saved[0].Network == nil || saved[0].Disabled || saved[1] != other {
		t.Fatalf("saved: %+v", saved)
	}
	_, reader := openRemoteStream(t, waitForRow(t, registry, "connected", ""))
	expectLine(t, reader, "remote\n")
	if sshCalls.Load() != 0 {
		t.Fatalf("SSH calls = %d", sshCalls.Load())
	}
}

// A Mac that pairs says which installation it is, so another one may say the same.
func TestRemoteServersAddByCodeCannotTakeOverAnotherMac(t *testing.T) {
	t.Parallel()
	mismatch := Failure{"identity_mismatch", "checkVersion"}
	t.Run("saved with its key", func(t *testing.T) {
		t.Parallel()
		mac, impostor := newTestMac(t), newTestMac(t)
		saved, secret := mac.pair(t)
		dir := savedDirect(t, saved, secret)
		registry := codeRegistry(t, dir, nil)
		waitForRow(t, registry, "connected", "")
		if _, failure := registry.AddByCode(t.Context(), impostor.relay.address, impostor.code(t), ""); failure != mismatch {
			t.Fatalf("add: %+v", failure)
		}
		if rows := savedIn(t, dir); len(rows) != 1 || rows[0].Network.Key != saved.Network.Key ||
			loadKeys(filepath.Join(dir, keysName))[testRemoteInstallation] != secret {
			t.Fatalf("saved: %+v", rows)
		}
	})
	t.Run("connected over SSH", func(t *testing.T) {
		t.Parallel()
		mac, impostor := newTestMac(t), newTestMac(t)
		door := newSSHDoor(mac)
		door.fixture.provision = func(network.Peer) (network.Provisioned, error) {
			return network.Provisioned{}, network.ErrUnavailable
		}
		dir, _ := savedTestRemote(t)
		registry := door.registry(t, dir)
		waitForRow(t, registry, "connected", "")
		for _, allowed := range []bool{false, true} {
			if allowed {
				door.allowNetwork(t)
			}
			if _, failure := registry.AddByCode(t.Context(), impostor.relay.address, impostor.code(t), ""); failure != mismatch {
				t.Fatalf("add, network allowed %t: %+v", allowed, failure)
			}
			onlySSH(t, registry, dir)
		}
		row, failure := registry.AddByCode(t.Context(), mac.relay.address, mac.code(t), "")
		if rows := savedIn(t, dir); failure.Code != "" || row.Route != "lan" || len(rows) != 1 || rows[0].Network.Key != mac.key(t) {
			t.Fatalf("add the Mac itself: %+v, %+v, saved %+v", row, failure, rows)
		}
	})
	t.Run("connected over SSH only during the check", func(t *testing.T) {
		t.Parallel()
		impostor := newTestMac(t)
		impostor.hold = make(chan struct{})
		door := newSSHDoor(newTestMac(t))
		dir, _ := savedTestRemote(t)
		registry := codeRegistry(t, dir, func(ctx context.Context, _ sshprofile.Profile, _ string) (*Link, Failure) {
			for impostor.serving.Load() == 0 && ctx.Err() == nil {
				time.Sleep(2 * time.Millisecond)
			}
			return sshStandInTo(t, door.fixture), Failure{}
		})
		added := make(chan Failure, 1)
		code := impostor.code(t)
		go func() {
			_, failure := registry.AddByCode(t.Context(), impostor.relay.address, code, "")
			added <- failure
		}()
		waitForRow(t, registry, "connected", "")
		close(impostor.hold)
		if failure := <-added; failure != mismatch {
			t.Fatalf("add: %+v", failure)
		}
		onlySSH(t, registry, dir)
	})
	t.Run("no answer over SSH", func(t *testing.T) {
		t.Parallel()
		impostor := newTestMac(t)
		dir, _ := savedTestRemote(t)
		registry := codeRegistry(t, dir, func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
			link := fakeSSHLink(testRemoteInstallation, func() {})
			link.SocketPath = filepath.Join(dir, "nothing-listens-here")
			return link, Failure{}
		})
		waitForRow(t, registry, "connected", "")
		if _, failure := registry.AddByCode(t.Context(), impostor.relay.address, impostor.code(t), ""); failure != (Failure{"connection_lost", "checkVersion"}) {
			t.Fatalf("add: %+v", failure)
		}
		onlySSH(t, registry, dir)
	})
	t.Run("a failed check", func(t *testing.T) {
		t.Parallel()
		impostor := newTestMac(t)
		newer := versionedRemoteProbeFrames(remoteVersionFixtures[0].terminal, remoteVersionFixtures[0].host)
		impostor.frames.Store(&newer)
		dir, _ := savedTestRemote(t)
		registry := codeRegistry(t, dir, func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
			return nil, Failure{"ssh_failed", "connect"}
		})
		if _, failure := registry.AddByCode(t.Context(), impostor.relay.address, impostor.code(t), ""); failure != (Failure{remoteViewerVersionLower, "checkVersion"}) {
			t.Fatalf("add: %+v", failure)
		}
		if saved := savedIn(t, dir)[0]; saved.Network != nil || len(loadKeys(filepath.Join(dir, keysName))) != 0 {
			t.Fatalf("saved: %+v", saved)
		}
	})
}

func TestRemoteServersAddByCodeTwiceAtOnce(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	dir := t.TempDir()
	registry := codeRegistry(t, dir, nil)
	code := mac.code(t)
	var adds sync.WaitGroup
	failures := make([]string, 2)
	for i := range failures {
		adds.Go(func() {
			_, failure := registry.AddByCode(t.Context(), mac.relay.address, code, "")
			failures[i] = failure.Code
		})
	}
	adds.Wait()
	if failures[0]+failures[1] != "code_expired" || len(savedIn(t, dir)) != 1 {
		t.Fatalf("failures %q, rows %+v", failures, savedIn(t, dir))
	}
}

func TestRemoteServersAddByCodeToADifferentVersion(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	newer := versionedRemoteProbeFrames(remoteVersionFixtures[0].terminal, remoteVersionFixtures[0].host)
	mac.frames.Store(&newer)
	mismatch := Failure{remoteViewerVersionLower, "checkVersion"}

	dir := t.TempDir()
	registry := codeRegistry(t, dir, nil)
	if _, failure := registry.AddByCode(t.Context(), mac.relay.address, mac.code(t), ""); failure != mismatch {
		t.Fatalf("new Mac: %+v", failure)
	}
	if rows, _ := registry.List(); len(rows) != 0 || len(savedIn(t, dir)) != 0 || len(loadKeys(filepath.Join(dir, keysName))) != 0 {
		t.Fatalf("saved a new Mac: %+v", rows)
	}

	// The other Mac has replaced the secret by now, so a saved one keeps the new one.
	saved, old := mac.pair(t)
	saved.Disabled = true
	dir = savedDirect(t, saved, old)
	registry = codeRegistry(t, dir, nil)
	if _, failure := registry.AddByCode(t.Context(), mac.relay.address, mac.code(t), ""); failure != mismatch {
		t.Fatalf("saved Mac: %+v", failure)
	}
	if secret := loadKeys(filepath.Join(dir, keysName))[testRemoteInstallation]; secret == "" || secret == old {
		t.Fatal("the new secret was not saved")
	}
	if rows := savedIn(t, dir); len(rows) != 1 || rows[0].Disabled {
		t.Fatalf("saved: %+v", rows)
	}
	waitForRow(t, registry, "offline", remoteViewerVersionLower)
}

func TestRemoteServersAddByCodeThatReachesNothing(t *testing.T) {
	t.Parallel()
	// A port that nothing listens on.
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	closed := listener.Addr().String()
	_ = listener.Close()
	registry := codeRegistry(t, t.TempDir(), nil)
	for address, want := range map[string]Failure{
		closed:             {"network_unreachable", "connect"},
		"203.0.113.7":      {"public_address", "connect"},
		"https://mini.lan": {Code: "invalid_request"},
	} {
		if _, failure := registry.AddByCode(t.Context(), address, "ABCD-EFGH-JKLM", ""); failure != want {
			t.Errorf("%s: %+v, want %+v", address, failure, want)
		}
	}
}

func TestSplitAddress(t *testing.T) {
	t.Parallel()
	for address, want := range map[string]struct {
		host string
		port uint16
	}{
		"mini.local": {"mini.local", 2704}, "mini.local:80": {"mini.local", 80},
		"10.0.10.10": {"10.0.10.10", 2704}, "10.0.10.10:9": {"10.0.10.10", 9},
		"fd00::1": {"fd00::1", 2704}, "[fd00::1]": {"fd00::1", 2704}, "[fd00::1]:80": {"fd00::1", 80},
		"fe80::1%en0": {"fe80::1%en0", 2704},
		"":            {}, ":80": {}, "mini.local:": {}, "mini.local:0": {}, "mini.local:65536": {},
		"[fd00::1": {}, "user@mini": {}, "mini.local/path": {},
	} {
		host, port, ok := splitAddress(address)
		if ok != (want.host != "") || ok && (host != want.host || port != want.port) {
			t.Errorf("splitAddress(%q) = %q, %d, %t", address, host, port, ok)
		}
	}
}

func TestRemoteServersAddWithAProfileRefusesASavedMac(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	dir := savedDirect(t, saved, secret)
	var closed atomic.Int32
	registry := directRegistry(t, dir, func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
		return fakeSSHLink(testRemoteInstallation, func() { closed.Add(1) }), Failure{}
	})

	if _, failure := registry.Add(t.Context(), testRemoteProfileID, ""); failure != (Failure{"duplicate_server", "checkVersion"}) ||
		closed.Load() != 1 {
		t.Fatalf("add: %+v, closed %d", failure, closed.Load())
	}
	if rows := savedIn(t, dir); len(rows) != 1 || rows[0].ProfileID != "" {
		t.Fatalf("saved: %+v", rows)
	}
}

func TestRemoteServersAProfileAddedWhileConnectingKeepsItsLabel(t *testing.T) {
	t.Parallel()
	registry := directRegistry(t, t.TempDir(), nil)
	entry := &remoteServerEntry{row: Row{SavedServer: SavedServer{ProfileID: testRemoteProfileID, Color: "#2288AA"}}}
	entry.row.setProfile(sshprofile.Profile{DisplayName: "Mini", Address: "mini.test"})
	// The supervisor began before the profile was added.
	registry.publish(t.Context(), entry, Row{Status: "connected"})
	if entry.row.Status != "connected" || entry.row.ProfileLabel != "Mini" || entry.row.Target != "mini.test" {
		t.Fatalf("row: %+v", entry.row)
	}
	// Then the profile was deleted.
	registry.publish(t.Context(), entry, Row{SavedServer: entry.row.SavedServer, Status: "offline"})
	if entry.row.ProfileLabel != "" || entry.row.Target != "" {
		t.Fatalf("row: %+v", entry.row)
	}
}

func TestRemoteServersAProfileGivesARemovedMacAWayIn(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, _ := mac.pair(t)
	registry := directRegistry(t, savedDirect(t, saved, "an old secret"), func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
		return fakeSSHLink(testRemoteInstallation, func() {}), Failure{}
	})
	waitForRow(t, registry, "offline", "not_paired")

	if failure := registry.SetProfile(t.Context(), saved.ID, testRemoteProfileID); failure.Code != "" {
		t.Fatal(failure)
	}
	if row := waitForRow(t, registry, "connected", ""); row.Route != "ssh" {
		t.Fatalf("row: %+v", row)
	}
}
