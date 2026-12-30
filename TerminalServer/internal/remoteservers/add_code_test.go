package remoteservers

import (
	"context"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"strings"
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
	if failure.Code != "" || added.Status != "connected" || added.Route != "lan" || added.DisplayName != "mini" ||
		added.Color != Palette[0] || added.InstallationID != testRemoteInstallation || added.Network != nil {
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
	if failure.Code != "" || again.ID != added.ID || again.DisplayName != "mini" || again.Status != "connected" {
		t.Fatalf("add again: %+v, %+v", again, failure)
	}
	if rows, _ := registry.List(); len(rows) != 1 || loadKeys(keys)[testRemoteInstallation] == secret {
		t.Fatalf("after adding again: %+v", rows)
	}
}

func TestRemoteServersAddByCodeGivesAVPNNameMoreTime(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	limits := make(chan time.Duration, 1)
	registry := newRegistry(t.TempDir(), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, func(r *Registry) {
			r.self = testViewer
			r.tunnelled = func(address string) bool { return address == "127.0.0.1" }
			r.dial = func(_ context.Context, _, _, _ string, _ uint16, _ string, given time.Duration) (*Link, Failure) {
				select {
				case limits <- given:
				default: // the saved row, trying again
				}
				return nil, Failure{"network_unreachable", "connect"}
			}
		})
	t.Cleanup(registry.Close)
	_, port, _ := net.SplitHostPort(mac.relay.address)
	if _, failure := registry.AddByCode(t.Context(), net.JoinHostPort("localhost", port), mac.code(t), ""); failure.Code != "" {
		t.Fatalf("failure = %+v", failure)
	}
	if limit := <-limits; limit != vpnLimit {
		t.Fatalf("checked for up to %v, want %v", limit, vpnLimit)
	}
}

func TestRemoteServersAddByCodeAgainKeepsTheRow(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	existing, _ := mac.pair(t)
	existing.DisplayName, existing.Color, existing.Disabled = "Studio", "#2288AA", true
	other := SavedServer{
		ID: "2E21EFD0-BB80-49F4-998A-C24B4CCE2179", ProfileID: testRemoteProfileID,
		DisplayName: "Other", InstallationID: strings.Repeat("3", 32), Disabled: true,
	}
	dir := t.TempDir()
	if err := Save(filepath.Join(dir, "remote-servers.json"), []SavedServer{existing, other}); err != nil {
		t.Fatal(err)
	}
	registry := codeRegistry(t, dir, nil)

	row, failure := registry.AddByCode(t.Context(), mac.relay.address, mac.code(t), "Another name")
	if failure.Code != "" || row.ID != existing.ID || row.DisplayName != "Studio" || row.Color != "#2288AA" ||
		row.Disabled || row.Route != "lan" {
		t.Fatalf("add: %+v, %+v", row, failure)
	}
	saved := savedIn(t, dir)
	if len(saved) != 2 || saved[0].ID != existing.ID || saved[0].Disabled || saved[1] != other {
		t.Fatalf("saved: %+v", saved)
	}
	_, reader := openRemoteStream(t, waitForRow(t, registry, "connected", ""))
	expectLine(t, reader, "remote\n")
}

// A Mac that pairs says which installation it is, so another one may say the same.
func TestRemoteServersAddByCodeCannotTakeOverAnotherMac(t *testing.T) {
	t.Parallel()
	t.Run("added with a code", func(t *testing.T) {
		t.Parallel()
		mac, impostor := newTestMac(t), newTestMac(t)
		saved, secret := mac.pair(t)
		dir := savedDirect(t, saved, secret)
		registry := codeRegistry(t, dir, nil)
		waitForRow(t, registry, "connected", "")
		if _, failure := registry.AddByCode(t.Context(), impostor.relay.address, impostor.code(t), ""); failure != (Failure{"identity_mismatch", "checkVersion"}) {
			t.Fatalf("add: %+v", failure)
		}
		if rows := savedIn(t, dir); len(rows) != 1 || rows[0].Network.Key != saved.Network.Key ||
			loadKeys(filepath.Join(dir, keysName))[testRemoteInstallation] != secret {
			t.Fatalf("saved: %+v", rows)
		}
	})
	t.Run("added over SSH", func(t *testing.T) {
		t.Parallel()
		impostor := newTestMac(t)
		dir, saved := savedTestRemote(t)
		registry := codeRegistry(t, dir, func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
			return fakeSSHLink(testRemoteInstallation, func() {}), Failure{}
		})
		waitForRow(t, registry, "connected", "")
		if _, failure := registry.AddByCode(t.Context(), impostor.relay.address, impostor.code(t), ""); failure != (Failure{"saved_over_ssh", "checkVersion"}) {
			t.Fatalf("add: %+v", failure)
		}
		row := waitForRow(t, registry, "connected", "")
		if rows := savedIn(t, dir); row.Route != "ssh" || len(rows) != 1 || rows[0].ProfileID != saved.ProfileID ||
			rows[0].Network != nil || len(loadKeys(filepath.Join(dir, keysName))) != 0 {
			t.Fatalf("row: %+v, saved: %+v", row, rows)
		}
	})
}

func TestRemoteServersAddByCodeCancelledSavesNothing(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	dir := t.TempDir()
	registry := codeRegistry(t, dir, nil)
	ctx, cancel := context.WithCancel(t.Context())
	registry.dial = func(ctx context.Context, _, _, _ string, _ uint16, _ string, _ time.Duration) (*Link, Failure) {
		cancel() // while the paired Mac is being checked
		<-ctx.Done()
		return nil, Failure{"network_unreachable", "connect"}
	}
	if _, failure := registry.AddByCode(ctx, mac.relay.address, mac.code(t), ""); failure.Code == "" {
		t.Fatal("a cancelled Add succeeded")
	}
	if rows := savedIn(t, dir); len(rows) != 0 || len(loadKeys(filepath.Join(dir, keysName))) != 0 {
		t.Fatalf("saved: %+v", rows)
	}
}

func TestRemoteServersAddByCodeTwiceAtOnce(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	dir := t.TempDir()
	registry := codeRegistry(t, dir, nil)
	var checking atomic.Int32
	release := make(chan struct{})
	dial := registry.dial
	registry.dial = func(ctx context.Context, id, secret, key string, port uint16, host string, limit time.Duration) (*Link, Failure) {
		if checking.Add(1) == 1 {
			<-release
		}
		return dial(ctx, id, secret, key, port, host, limit)
	}
	add := func(code string) <-chan Failure {
		done := make(chan Failure, 1)
		go func() {
			_, failure := registry.AddByCode(t.Context(), mac.relay.address, code, "")
			done <- failure
		}()
		return done
	}

	first := add(mac.code(t))
	eventually(t, func() bool { return checking.Load() == 1 })
	second := add(mac.code(t))
	// Long enough for the second to finish, if it did not wait for the first.
	time.Sleep(100 * time.Millisecond)
	close(release)
	for _, done := range []<-chan Failure{first, second} {
		if failure := <-done; failure.Code != "" {
			t.Fatal(failure)
		}
	}
	rows := savedIn(t, dir)
	if len(rows) != 1 {
		t.Fatalf("rows %+v", rows)
	}
	conn, err := network.Dial(t.Context(), mac.relay.address, rows[0].Network.Key, testViewer.ID, loadKeys(filepath.Join(dir, keysName))[testRemoteInstallation])
	if err != nil {
		t.Fatalf("the saved secret: %v", err)
	}
	conn.Abort()
}

func TestRemoteServersAddByCodeToADifferentVersion(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	newer := versionedRemoteProbeFrames(remoteVersionFixtures[0].terminal, remoteVersionFixtures[0].host)
	mac.frames.Store(&newer)

	dir := t.TempDir()
	registry := codeRegistry(t, dir, nil)
	added, failure := registry.AddByCode(t.Context(), mac.relay.address, mac.code(t), "")
	if failure.Code != "" || added.Status != "connecting" || added.DisplayName != "mini" || added.Color == "" {
		t.Fatalf("new Mac: %+v, %+v", added, failure)
	}
	if len(savedIn(t, dir)) != 1 || loadKeys(filepath.Join(dir, keysName))[testRemoteInstallation] == "" {
		t.Fatal("the new Mac was not saved")
	}
	waitForRow(t, registry, "offline", remoteViewerVersionLower)
	// Updated.
	same := goodRemoteProbeFrames()
	mac.frames.Store(&same)
	registry.Kick()
	waitForRow(t, registry, "connected", "")
	mac.frames.Store(&newer)

	// The other Mac has replaced the secret by now, so a saved one keeps the new one.
	saved, old := mac.pair(t)
	saved.Disabled = true
	dir = savedDirect(t, saved, old)
	registry = codeRegistry(t, dir, nil)
	if _, failure := registry.AddByCode(t.Context(), mac.relay.address, mac.code(t), ""); failure.Code != "" {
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

func TestRemoteServersAddByCodeWhenAnotherMacAnswersTheCheck(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	other := goodRemoteProbeFrames()
	other.info = strings.ReplaceAll(other.info, testRemoteInstallation, strings.Repeat("3", 32))
	mac.frames.Store(&other)
	dir := t.TempDir()
	registry := codeRegistry(t, dir, nil)
	if _, failure := registry.AddByCode(t.Context(), mac.relay.address, mac.code(t), ""); failure != (Failure{"identity_mismatch", "checkVersion"}) {
		t.Fatalf("failure = %+v", failure)
	}
	if rows, _ := registry.List(); len(rows) != 0 || len(savedIn(t, dir)) != 0 {
		t.Fatalf("saved: %+v", rows)
	}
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
		closed:             {"network_refused", "connect"},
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
