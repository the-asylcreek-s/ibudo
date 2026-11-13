package main

import (
	"context"
	"os"
	"path/filepath"
	"strings"
)

type hostPeerKey struct{}
type hostPeerAuthorization struct{ directOwnerGUI bool }

func directOwnerGUI(ctx context.Context) bool {
	peer, _ := ctx.Value(hostPeerKey{}).(hostPeerAuthorization)
	return peer.directOwnerGUI
}

// Only the GUI containing this installed helper may use native protected APIs.
// A standalone build or a helper launched from another layout has no such peer.
func containingOwnerGUI() string {
	executable, err := os.Executable()
	if err != nil {
		return ""
	}
	executable, err = filepath.EvalSymlinks(executable)
	if err != nil {
		return ""
	}
	helper := filepath.Dir(filepath.Dir(filepath.Dir(executable)))
	if filepath.Base(helper) != "IbudoTerminalServer.app" {
		return ""
	}
	gui := filepath.Dir(filepath.Dir(filepath.Dir(helper)))
	if !strings.HasSuffix(gui, ".app") || helper != filepath.Join(gui, "Contents", "Helpers", "IbudoTerminalServer.app") {
		return ""
	}
	return gui
}
