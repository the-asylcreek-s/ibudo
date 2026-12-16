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

func TestNvimServerHoldsOneEntryAndFreesItOnUnregister(t *testing.T) {
	t.Parallel()
	s, base := fixture(t)
	first, err := s.RegisterOwned(nvimRequest(base, "first", 1, 10), nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.RegisterOwned(nvimRequest(base, "other-server", 1, 11), nil); err != nil {
		t.Fatalf("another Neovim refused: %v", err)
	}
	if _, err := s.RegisterOwned(nvimRequest(base, "second", 1, 10), nil); err == nil || err.Error() != "duplicate_tool_owner" {
		t.Fatalf("second entry for the server: %v, want duplicate_tool_owner", err)
	}
	s.Unregister(first.RegistrationID)
	if _, err := s.RegisterOwned(nvimRequest(base, "second", 1, 10), nil); err != nil {
		t.Fatalf("after the first entry left: %v", err)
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
