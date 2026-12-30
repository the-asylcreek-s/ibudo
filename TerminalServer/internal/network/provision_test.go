package network

import (
	"bytes"
	"errors"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

func expectProvision(t *testing.T, server *Server, self Peer, want error) Provisioned {
	t.Helper()
	got, err := server.Provision(self)
	if !errors.Is(err, want) || want != nil && !reflect.DeepEqual(got, Provisioned{}) {
		t.Fatalf("provisioning gave %v, want %v", err, want)
	}
	return got
}

func TestProvisionThenAgain(t *testing.T) {
	t.Parallel()
	server, changes := pairingServer(t, t.TempDir())
	first := expectProvision(t, server, testBook, nil)
	await(t, "a new device", changes)
	if got := status(t, server); first.Key != got.Key || first.Port != got.Port || first.Addresses == nil {
		t.Fatal(first.Key == got.Key, first.Port, first.Addresses)
	}
	open, _, err := openStream(t, server, first.Secret)
	if err != nil {
		t.Fatal(err)
	}

	second := expectProvision(t, server, testBook, nil)
	open.SetReadDeadline(time.Now().Add(15 * time.Second))
	if _, err := open.Read(make([]byte, 1)); err == nil || errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatal("the replaced stream stayed open:", err)
	}
	if _, response, err := openStream(t, server, first.Secret); err == nil || response == nil || response.StatusCode != http.StatusUnauthorized {
		t.Fatal("the old secret still works:", err)
	}
	if _, _, err := openStream(t, server, second.Secret); err != nil {
		t.Fatal(err)
	}
	if devices := status(t, server).Devices; len(devices) != 1 {
		t.Fatal(devices)
	}
}

func TestProvisionRefusals(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	server, _ := openTest(t, dir)
	bad := Peer{ID: testBook.ID, Name: " "}
	expectProvision(t, server, bad, ErrInvalidRequest)
	expectProvision(t, server, testServerPeer, ErrOff)
	if err := server.SetEnabled(true); err != nil {
		t.Fatal(err)
	}
	expectProvision(t, server, testServerPeer, ErrDuplicateServer)
	// The device cannot be saved.
	if err := os.Chmod(dir, 0500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(dir, 0700) })
	expectProvision(t, server, testBook, ErrUnavailable)
	if devices := status(t, server).Devices; len(devices) != 0 {
		t.Fatal(devices)
	}
	server.Close()
	expectProvision(t, server, testBook, ErrUnavailable)
}

func TestProvisionWhileNotListening(t *testing.T) {
	t.Parallel()
	other, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer other.Close()
	server := Open(t.TempDir(), other.Addr().String(), testServerPeer, func(net.Conn) {}, func() {})
	t.Cleanup(server.Close)
	if err := server.SetEnabled(true); err != nil {
		t.Fatal(err)
	}
	if _, err := server.Provision(testBook); err == nil || err.Error() != "port_in_use" {
		t.Fatal(err)
	}
	if devices := status(t, server).Devices; len(devices) != 0 {
		t.Fatal(devices)
	}
}

func TestRemovedDeviceNeedsACode(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	saved := func() []byte {
		t.Helper()
		data, err := os.ReadFile(filepath.Join(dir, accessName))
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	server, _ := pairingServer(t, dir)
	// Removing an ID that is not paired does not block it.
	if err := server.RemoveDevice(testBook.ID); err != nil {
		t.Fatal(err)
	}
	expectProvision(t, server, testBook, nil)
	if err := server.RemoveDevice(testBook.ID); err != nil {
		t.Fatal(err)
	}
	removed := saved()
	expectProvision(t, server, testBook, ErrDeviceRemoved)
	server.Close()

	server, _ = openTest(t, dir)
	server.Start()
	expectProvision(t, server, testBook, ErrDeviceRemoved)
	if !bytes.Equal(saved(), removed) {
		t.Fatal("a refusal changed the file")
	}
	expectPair(t, server, startPairing(t, server), testBook, nil)
	if strings.Contains(string(saved()), `"removed"`) {
		t.Fatal("still listed as removed")
	}
	expectProvision(t, server, testBook, nil)
}
