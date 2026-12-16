package remotetool

import (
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
		Address:    Address{SessionAddress: base.Address.SessionAddress, ToolKind: "tmux", ToolInstanceID: instance, ToolGeneration: generation},
		CWD:        &cwd,
		SocketPath: ownedSocketPath,
		ClientID:   ownedClientTTY,
		Tmux:       &Tmux{ServerID: "4242", SessionID: "$1", WindowID: "@1", PaneID: "%1", Targets: []Target{}},
	}
}

func TestSingleTmuxEntryIsCurrent(t *testing.T) {
	t.Parallel()
	s, base := fixture(t)
	owned, err := s.RegisterOwned(tmuxRequest(base, "owned", 1), nil)
	if err != nil {
		t.Fatal(err)
	}
	snapshot := s.Observation()
	if len(snapshot.Registrations) != 1 || snapshot.Registrations[0].RegistrationID != owned.RegistrationID || !snapshot.Registrations[0].IsCurrent {
		t.Fatalf("snapshot %+v, want the one tmux entry, current", snapshot.Registrations)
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

func TestTmuxEntriesOfOtherClientsCoexist(t *testing.T) {
	t.Parallel()
	s, base := fixture(t)
	elsewhere := tmuxRequest(base, "elsewhere", 1)
	elsewhere.ClientID = "/dev/ttys099"
	if _, err := s.RegisterOwned(elsewhere, nil); err != nil {
		t.Fatal(err)
	}
	if _, err := s.RegisterOwned(tmuxRequest(base, "owned", 1), nil); err != nil {
		t.Fatal(err)
	}
	if got := len(s.Observation().Registrations); got != 2 {
		t.Fatalf("%d registrations, want 2", got)
	}
}

func TestTmuxAnchorFollowsTheOwnedEntry(t *testing.T) {
	t.Parallel()
	s, base := fixture(t)
	if _, _, ok := s.TmuxAnchor(ownedClientTTY); ok {
		t.Fatal("anchor without an entry")
	}
	unanchored, err := s.RegisterOwned(tmuxRequest(base, "unanchored", 1), nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, _, ok := s.TmuxAnchor(ownedClientTTY); ok {
		t.Fatal("an entry without a pane has no anchor")
	}
	s.Unregister(unanchored.RegistrationID)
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
