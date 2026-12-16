package remotetool

import (
	"testing"
)

func nvimRequest(base Request, instance string, generation uint64, pid int) Request {
	r := base
	r.Address.ToolInstanceID = instance
	r.Address.ToolGeneration = generation
	r.ProcessID = pid
	return r
}

func TestOwnedNvimTakesOverPluginEntryAndPluginIsRefusedAfterwards(t *testing.T) {
	t.Parallel()
	s, base := fixture(t)
	if _, err := s.Apply(nvimRequest(base, "plugin", 1, 10)); err != nil {
		t.Fatal(err)
	}
	other := nvimRequest(base, "plugin-other", 1, 11) // another Neovim, same socket path reused
	if _, err := s.Apply(other); err != nil {
		t.Fatal(err)
	}

	owned, err := s.RegisterOwned(nvimRequest(base, "owned", 1, 10), nil)
	if err != nil {
		t.Fatalf("owned registration refused: %v", err)
	}
	snapshot := s.Current()
	if len(snapshot.Registrations) != 2 {
		t.Fatalf("snapshot %+v: want the owned entry and the plugin entry of the other Neovim", snapshot.Registrations)
	}
	ids := map[string]bool{}
	for _, r := range snapshot.Registrations {
		ids[r.Address.ToolInstanceID] = true
	}
	if !ids["owned"] || !ids["plugin-other"] || ids["plugin"] {
		t.Fatalf("instances %v", ids)
	}
	for _, instance := range []string{"plugin", "plugin-again"} {
		if _, err := s.Apply(nvimRequest(base, instance, 2, 10)); err == nil || err.Error() != "duplicate_tool_owner" {
			t.Fatalf("plugin %s after takeover: %v, want duplicate_tool_owner", instance, err)
		}
	}
	if _, err := s.RegisterOwned(nvimRequest(base, "owned-again", 1, 10), nil); err == nil || err.Error() != "duplicate_tool_owner" {
		t.Fatalf("second owned entry for the server: %v, want duplicate_tool_owner", err)
	}
	// Once the owned entry is gone, the plugin may register again.
	s.Unregister(owned.RegistrationID)
	if _, err := s.Apply(nvimRequest(base, "plugin", 3, 10)); err != nil {
		t.Fatalf("plugin after the owned entry left: %v", err)
	}
}

func TestOnTmuxPaneReplaysKnownClients(t *testing.T) {
	t.Parallel()
	s, base := fixture(t)
	anchor := tmuxAnchor{panePID: 77, paneTTY: "/dev/ttys050", paneID: "%4", command: "nvim"}
	if _, err := s.registerOwned(tmuxRequest(base, "owned", 1), nil, anchor); err != nil {
		t.Fatal(err)
	}
	var got []TmuxPane
	s.OnTmuxPane(func(p TmuxPane, present bool) {
		if present {
			got = append(got, p)
		}
	})
	want := TmuxPane{ClientTTY: ownedClientTTY, PaneID: "%4", PID: 77, TTY: "/dev/ttys050", Command: "nvim"}
	if len(got) != 1 || got[0] != want {
		t.Fatalf("replayed %+v, want %+v", got, want)
	}
}
