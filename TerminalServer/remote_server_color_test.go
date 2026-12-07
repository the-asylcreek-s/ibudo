package main

import (
	"context"
	"fmt"
	"path/filepath"
	"testing"
	"time"

	"ibudo-terminal-server/internal/sshprofile"
)

func TestRemoteServerColorsAllocateAndBackfill(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "remote-servers.json")
	legacy := savedRemoteServer{
		ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", ProfileID: testRemoteProfileID,
		DisplayName: "Legacy", InstallationID: testRemoteInstallation,
	}
	if err := saveRemoteServers(path, []savedRemoteServer{legacy}); err != nil {
		t.Fatal(err)
	}
	connected := make(chan struct{}, 1)
	profileReader := func(_ context.Context, id string) (sshprofile.Profile, string) {
		return sshprofile.Profile{ID: id}, ""
	}
	connect := func(_ context.Context, profile sshprofile.Profile) (*remoteServerLink, remoteServerFailure) {
		installation := fmt.Sprintf("%032s", profile.ID[len(profile.ID)-12:])
		if profile.ID == legacy.ProfileID {
			installation = legacy.InstallationID
		}
		return &remoteServerLink{
			info: remoteServerProbe{remoteServerVersion: remoteServerVersion{Hostname: "Mini"},
				InstallationID: installation, Epoch: testRemoteEpoch},
			close: func() {},
		}, remoteServerFailure{}
	}
	registry := newRemoteServers(dir, "local", func() uint64 {
		select {
		case connected <- struct{}{}:
		default:
		}
		return 0
	}, nil, profileReader, connect)
	defer registry.close()
	select {
	case <-connected:
	case <-time.After(5 * time.Second):
		t.Fatal("legacy row did not reconnect")
	}
	for i := 1; i <= len(remoteServerPalette); i++ {
		row, failure := registry.add(t.Context(), fmt.Sprintf("D644173E-436D-4202-AC5B-%012d", i), "")
		want := remoteServerPalette[i%len(remoteServerPalette)]
		if failure.code != "" || row.Color != want {
			t.Fatalf("add %d assigned %q, want %q (failure: %+v)", i, row.Color, want, failure)
		}
	}
	saved, err := loadRemoteServers(path, "local")
	if err != nil || len(saved) != len(remoteServerPalette)+1 || saved[0].Color != remoteServerPalette[0] {
		t.Fatalf("legacy color was not backfilled: %+v, %v", saved, err)
	}
}
