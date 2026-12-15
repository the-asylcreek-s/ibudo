package remotetool

import (
	"net"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
)

const (
	ownedSocketPath = "/tmp/ibudo-owned.sock"
	ownedClientTTY  = "/dev/ttys042"
)

func tmuxRequest(base Request, instance string, generation uint64) Request {
	cwd := "/work"
	return Request{
		Method:     "tool.register",
		Address:    Address{SessionAddress: base.Address.SessionAddress, ToolKind: "tmux", ToolInstanceID: instance, ToolGeneration: generation},
		CWD:        &cwd,
		SocketPath: ownedSocketPath,
		ClientID:   ownedClientTTY,
		Tmux:       &Tmux{ServerID: "4242", SessionID: "$1", WindowID: "@1", PaneID: "%1", Targets: []Target{}},
	}
}

func TestOwnedTmuxTakesOverPluginEntryAndPluginIsRefusedAfterwards(t *testing.T) {
	t.Parallel()
	s, base := fixture(t)
	value, err := s.Apply(tmuxRequest(base, "plugin", 1))
	if err != nil {
		t.Fatal(err)
	}
	plugin := value.(Registration)

	owned, err := s.RegisterOwned(tmuxRequest(base, "owned", 1), nil)
	if err != nil {
		t.Fatalf("owned registration refused: %v", err)
	}
	snapshot := s.Current()
	if len(snapshot.Registrations) != 1 || snapshot.Registrations[0].RegistrationID != owned.RegistrationID {
		t.Fatalf("snapshot %+v, want only the owned entry", snapshot.Registrations)
	}
	if !snapshot.Registrations[0].IsCurrent {
		t.Fatal("the single tmux entry should be current")
	}
	// The displaced plugin's heartbeats fail, so it registers again; it is refused.
	heartbeat := Request{Method: "tool.heartbeat", Address: plugin.Address, RegistrationID: plugin.RegistrationID, RegistrationGeneration: plugin.RegistrationGeneration, CapabilityID: plugin.CapabilityID, Sequence: 1}
	if _, err := s.Apply(heartbeat); err == nil || err.Error() != "stale_tool_identity" {
		t.Fatalf("displaced plugin heartbeat: %v", err)
	}
	if _, err := s.Apply(tmuxRequest(base, "plugin", 2)); err == nil || err.Error() != "duplicate_tool_owner" {
		t.Fatalf("later plugin registration: %v, want duplicate_tool_owner", err)
	}
	if _, err := s.Apply(tmuxRequest(base, "plugin-again", 1)); err == nil || err.Error() != "duplicate_tool_owner" {
		t.Fatalf("another plugin instance: %v, want duplicate_tool_owner", err)
	}
}

func TestOwnedTmuxRefusedWhileAnotherOwnedEntryHoldsTheClient(t *testing.T) {
	t.Parallel()
	s, base := fixture(t)
	if _, err := s.RegisterOwned(tmuxRequest(base, "first", 1), nil); err != nil {
		t.Fatal(err)
	}
	if _, err := s.RegisterOwned(tmuxRequest(base, "second", 1), nil); err == nil || err.Error() != "duplicate_tool_owner" {
		t.Fatalf("second owned entry: %v, want duplicate_tool_owner", err)
	}
}

func TestOwnedTmuxTakeoverKeepsPluginEntriesOfOtherClients(t *testing.T) {
	t.Parallel()
	s, base := fixture(t)
	elsewhere := tmuxRequest(base, "plugin-other", 1)
	elsewhere.ClientID = "/dev/ttys099"
	if _, err := s.Apply(elsewhere); err != nil {
		t.Fatal(err)
	}
	if _, err := s.RegisterOwned(tmuxRequest(base, "owned", 1), nil); err != nil {
		t.Fatal(err)
	}
	if got := len(s.Current().Registrations); got != 2 {
		t.Fatalf("%d registrations: a plugin entry for another client must stay", got)
	}
}

func TestTmuxAnchorFollowsTheOwnedEntry(t *testing.T) {
	t.Parallel()
	s, base := fixture(t)
	if _, _, ok := s.TmuxAnchor(ownedClientTTY); ok {
		t.Fatal("anchor without an entry")
	}
	if _, err := s.Apply(tmuxRequest(base, "plugin", 1)); err != nil {
		t.Fatal(err)
	}
	if _, _, ok := s.TmuxAnchor(ownedClientTTY); ok {
		t.Fatal("a plugin entry has no anchor")
	}
	reg, err := s.registerOwned(tmuxRequest(base, "owned", 1), nil, tmuxAnchor{panePID: 77, paneTTY: "/dev/ttys050"})
	if err != nil {
		t.Fatal(err)
	}
	if pid, tty, ok := s.TmuxAnchor(ownedClientTTY); !ok || pid != 77 || tty != "/dev/ttys050" {
		t.Fatalf("anchor %d %q %v", pid, tty, ok)
	}
	if _, _, ok := s.TmuxAnchor("/dev/ttys099"); ok {
		t.Fatal("anchor for another client")
	}
	if err := s.updateOwned(reg.RegistrationID, tmuxRequest(base, "", 0), &tmuxAnchor{panePID: 78, paneTTY: "/dev/ttys051"}); err != nil {
		t.Fatal(err)
	}
	if pid, tty, _ := s.TmuxAnchor(ownedClientTTY); pid != 78 || tty != "/dev/ttys051" {
		t.Fatalf("anchor after update %d %q", pid, tty)
	}
	if err := s.UpdateOwned(reg.RegistrationID, tmuxRequest(base, "", 0)); err != nil { // no anchor given: unchanged
		t.Fatal(err)
	}
	if pid, _, _ := s.TmuxAnchor(ownedClientTTY); pid != 78 {
		t.Fatal("UpdateOwned changed the anchor")
	}
	s.Unregister(reg.RegistrationID)
	if _, _, ok := s.TmuxAnchor(ownedClientTTY); ok {
		t.Fatal("anchor outlived the entry")
	}
}

func TestOwnedTmuxIsVisibleToHostObservers(t *testing.T) {
	t.Parallel()
	s, base := fixture(t)
	dir, err := os.MkdirTemp("/tmp", "ibt-own-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	listener, err := net.Listen("unix", filepath.Join(dir, "s"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	var seen atomic.Value
	s.ObserveHostTmuxClients(ownedClientTTY, func(clients []HostTmuxClient) { seen.Store(clients) })
	r := tmuxRequest(base, "owned", 1)
	r.SocketPath = filepath.Join(dir, "s")
	if _, err := s.RegisterOwned(r, nil); err != nil {
		t.Fatal(err)
	}
	want := HostTmuxClient{SocketPath: r.SocketPath, ServerPID: 4242, SessionID: "$1", TTY: ownedClientTTY}
	if clients, _ := seen.Load().([]HostTmuxClient); len(clients) != 1 || clients[0] != want {
		t.Fatalf("host clients %+v, want [%+v]", clients, want)
	}
}

func TestServiceCloseRunsHooksOnceAndLateHooksAtOnce(t *testing.T) {
	t.Parallel()
	s, _ := fixture(t)
	var calls atomic.Int32
	s.OnClose(func() { calls.Add(1) })
	s.Close()
	s.Close()
	if calls.Load() != 1 {
		t.Fatalf("hook ran %d times", calls.Load())
	}
	s.OnClose(func() { calls.Add(1) })
	if calls.Load() != 2 {
		t.Fatal("a hook added after Close did not run")
	}
}
