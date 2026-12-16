package remotetool

import (
	"encoding/json"
	"math"
	"os"
	"strings"
	"sync"
	"testing"

	"ibudo-remote/tmuxwatch"
)

// A tmux update the snapshot limit rejects must take the entry down, not leave the old one up.
func TestTmuxBindingUnregistersAnEntryWhoseUpdateIsRejected(t *testing.T) {
	t.Parallel()
	s, base := fixture(t)
	var mu sync.Mutex
	var calls []bool
	s.OnTmuxPane(func(pane TmuxPane, present bool) {
		if pane.ClientTTY != ownedClientTTY {
			t.Errorf("hook for client %q", pane.ClientTTY)
		}
		mu.Lock()
		calls = append(calls, present)
		mu.Unlock()
	})
	state := func(cwd string) tmuxwatch.State {
		return tmuxwatch.State{
			Server:  tmuxwatch.ServerKey{Socket: ownedSocketPath, PID: 4242},
			Clients: []tmuxwatch.ClientRow{{TTY: ownedClientTTY, SessionID: "$1", WindowID: "@1", PaneID: "%1", CWD: cwd}},
			Panes:   []tmuxwatch.PaneRow{{SessionID: "$1", WindowID: "@1", PaneID: "%1", PID: 77, TTY: "/dev/ttys050", Command: "zsh"}},
		}
	}
	b := &tmuxBinding{d: &tmuxDiscoverer{s: s, instance: "discovered"}, tty: ownedClientTTY, instance: "discovered"}
	b.apply(state("/work"))
	if len(tmuxRegistrations(s)) != 1 || b.regID == "" {
		t.Fatalf("first apply registered %d entries", len(tmuxRegistrations(s)))
	}

	// Leave less room than a long cwd needs.
	size := func() int {
		snapshot := s.Observation()
		snapshot.Revision = math.MaxUint64
		data, _ := json.Marshal(snapshot)
		return len(data)
	}
	const room = 1500
	reg, err := s.RegisterOwned(Request{Address: Address{base.Address.SessionAddress, "nvim", "editor", 1}, ProcessID: os.Getpid(), RPCPath: "/remote/nvim.sock"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	budget := MaximumSnapshotBytes - size() - room
	var buffers []string
	for budget > 4003 && len(buffers) < 16 { // a 3998-character path costs 4003 bytes with quotes and comma
		buffers = append(buffers, "/"+strings.Repeat("a", 3999))
		budget -= 4003
	}
	if budget > 4 && len(buffers) < 16 {
		buffers = append(buffers, "/"+strings.Repeat("a", budget-4))
	}
	if err := s.UpdateOwned(reg.RegistrationID, Request{Buffers: buffers}); err != nil {
		t.Fatal(err)
	}
	if left := MaximumSnapshotBytes - size(); left < 0 || left > room+16 {
		t.Fatalf("%d bytes left, want about %d", left, room)
	}

	b.apply(state("/" + strings.Repeat("c", 3999)))

	registrations := s.Observation().Registrations
	if len(registrations) != 1 || registrations[0].Address.ToolKind != "nvim" {
		t.Fatalf("registrations after the rejected update: %+v", registrations)
	}
	if b.regID != "" || b.last != nil {
		t.Fatalf("binding still holds the entry: %q", b.regID)
	}
	mu.Lock()
	defer mu.Unlock()
	if len(calls) != 2 || !calls[0] || calls[1] {
		t.Fatalf("tmux pane hook calls %v, want [true false]", calls)
	}
}
