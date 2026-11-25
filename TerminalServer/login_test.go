package main

import (
	"path/filepath"
	"testing"
)

func TestLoginServerPaths(t *testing.T) {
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
