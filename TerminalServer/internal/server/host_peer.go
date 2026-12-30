package server

import (
	"context"
	"net"
	"os"
	"path/filepath"
	"strings"
)

type hostPeerKey struct{}
type hostPeerAuthorization struct {
	directOwnerGUI bool
	unixSocket     bool // the app, or an SSH forward; never a network stream
}

// withHostPeer records who is at the other end of conn.
func withHostPeer(ctx context.Context, conn net.Conn) context.Context {
	peer := authenticateHostPeer(conn)
	_, peer.unixSocket = conn.(*net.UnixConn)
	return context.WithValue(ctx, hostPeerKey{}, peer)
}

func unixSocketPeer(ctx context.Context) bool {
	peer, _ := ctx.Value(hostPeerKey{}).(hostPeerAuthorization)
	return peer.unixSocket
}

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
	return ownerGUIForExecutable(executable)
}

func ownerGUIForExecutable(executable string) string {
	if executable == "" {
		return ""
	}
	executable, err := filepath.EvalSymlinks(executable)
	if err != nil {
		return ""
	}
	// The app embeds the helper as Contents/Helpers/<app executable>Server.app.
	name := filepath.Base(executable)
	helper := filepath.Dir(filepath.Dir(filepath.Dir(executable)))
	if !strings.HasSuffix(name, "Server") || filepath.Base(helper) != name+".app" {
		return ""
	}
	gui := filepath.Dir(filepath.Dir(filepath.Dir(helper)))
	if !strings.HasSuffix(gui, ".app") || helper != filepath.Join(gui, "Contents", "Helpers", name+".app") {
		return ""
	}
	return gui
}
