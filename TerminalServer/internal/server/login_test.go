package server

import (
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

func TestLoginServerPaths(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	for _, namespace := range []string{"Ibudo", "IbudoDebug", "IbudoIBD141Check"} {
		t.Run(namespace, func(t *testing.T) {
			socket, state, err := loginServerPaths(home, namespace)
			wantState := filepath.Join(home, "Library", "Application Support", namespace, "server")
			if err != nil || state != wantState || socket != filepath.Join(wantState, "server.sock") {
				t.Fatalf("login paths = %q, %q, %v; want socket and state under %q", socket, state, err, wantState)
			}
		})
	}
	for _, namespace := range []string{"", " ", ".", "..", "../Ibudo", "nested/Ibudo", "/Ibudo"} {
		if _, _, err := loginServerPaths(home, namespace); err == nil {
			t.Errorf("accepted invalid login namespace %q", namespace)
		}
	}
}

func TestLoginLeavesOlderLiveHelperRunning(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	socket := filepath.Join(dir, "s")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	replied := make(chan error, 1)
	go func() {
		conn, err := listener.Accept()
		if err == nil {
			defer conn.Close()
			var hello request
			err = json.NewDecoder(conn).Decode(&hello)
			if err == nil {
				err = json.NewEncoder(conn).Encode(event{
					Type: "hello", ProtocolVersion: hostapi.TerminalProtocolVersion, ServerID: "old", ServerPID: os.Getpid(),
				})
			}
		}
		replied <- err
	}()
	_, _, err = ensureServerWith(socket, dir, "", false,
		func(string, time.Time) error { t.Error("login checked a replacement"); return nil },
		func(string, string, time.Time) (string, bool, error) {
			t.Error("login launched a replacement")
			return "", false, nil
		}, true)
	if err != errStorageUpgradeRequired {
		t.Fatalf("login result = %v", err)
	}
	if err := <-replied; err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(dir, "server.sqlite")); !os.IsNotExist(err) {
		t.Fatalf("login touched storage: %v", err)
	}
}
