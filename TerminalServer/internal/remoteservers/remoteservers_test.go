package remoteservers

import (
	"context"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/sshprofile"
)

const testRemoteProfileID = "D644173E-436D-4202-AC5B-12314CBD29E4"

const testRemoteInstallation = "11111111111111111111111111111111"

const testRemoteEpoch = "22222222222222222222222222222222"

func TestRemoteServersFileRoundTrip(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "remote-servers.json")
	want := SavedServer{
		ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", ProfileID: testRemoteProfileID,
		DisplayName: "mini", InstallationID: testRemoteInstallation, Color: "#2288AA",
	}
	if err := Save(path, []SavedServer{want}); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(path)
	if err != nil || info.Mode().Perm() != 0600 {
		t.Fatalf("registry file permissions: %v, %v", info, err)
	}
	rows, err := Load(path, "local")
	if err != nil || len(rows) != 1 || rows[0] != want {
		t.Fatalf("load: %+v, %v", rows, err)
	}
	want.Disabled = true
	if err := Save(path, []SavedServer{want}); err != nil {
		t.Fatal(err)
	}
	rows, err = Load(path, "local")
	if err != nil || len(rows) != 1 || rows[0] != want || !rows[0].Disabled {
		t.Fatalf("load disabled: %+v, %v", rows, err)
	}
	if _, err := Load(path, testRemoteInstallation); err == nil {
		t.Fatal("accepted a saved pin matching the local installation")
	}
}

func TestRemoteServersTurnOffAfterReconnectBudget(t *testing.T) {
	oldBudget := remoteReconnectBudget
	remoteReconnectBudget = 500 * time.Millisecond
	t.Cleanup(func() { remoteReconnectBudget = oldBudget })

	dir := t.TempDir()
	path := filepath.Join(dir, "remote-servers.json")
	pin := SavedServer{
		ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", ProfileID: testRemoteProfileID,
		DisplayName: "Mini", InstallationID: testRemoteInstallation,
	}
	if err := Save(path, []SavedServer{pin}); err != nil {
		t.Fatal(err)
	}
	var connectCalls atomic.Int32
	connect := func(context.Context, sshprofile.Profile) (*Link, Failure) {
		connectCalls.Add(1)
		return nil, Failure{"connection_lost", "connect"}
	}
	events := make(chan activity.Event, 1)
	registry := New(dir, "local", func() uint64 { return 0 },
		func(event activity.Event) { events <- event },
		func(_ context.Context, id string) (sshprofile.Profile, string) {
			return sshprofile.Profile{ID: id, DisplayName: "Mini", Address: "mini.test"}, ""
		}, connect)
	t.Cleanup(registry.Close)

	var event activity.Event
	select {
	case event = <-events:
	case <-time.After(5 * time.Second):
		t.Fatal("server did not give up")
	}
	if event.EventType != "remote_server.reconnect_gave_up" || event.Category != "ssh" || event.Status != "failed" ||
		event.DiagnosticCode != "reconnect_gave_up" || event.Context.ScopeID == nil || *event.Context.ScopeID != pin.ID ||
		event.Metadata["code"] != "connection_lost" {
		t.Fatalf("unexpected event: %+v", event)
	}
	// Backoff starts at one second, so the second failure exhausts the budget.
	if calls := connectCalls.Load(); calls != 2 {
		t.Fatalf("connect calls = %d, want 2", calls)
	}
	rows, code := registry.List()
	if code != "" || len(rows) != 1 || rows[0].Status != "off" || !rows[0].Disabled || rows[0].Reason != nil {
		t.Fatalf("row after giving up: %+v, %q", rows, code)
	}
	if saved, err := Load(path, "local"); err != nil || len(saved) != 1 || !saved[0].Disabled {
		t.Fatalf("saved after giving up: %+v, %v", saved, err)
	}

	if code := registry.SetEnabled(pin.ID, true); code != "" {
		t.Fatal(code)
	}
	deadline := time.Now().Add(5 * time.Second)
	for connectCalls.Load() < 3 {
		if time.Now().After(deadline) {
			t.Fatal("turning the server on did not reconnect")
		}
		time.Sleep(10 * time.Millisecond)
	}
}
