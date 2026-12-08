package server

import (
	"errors"
	"testing"
)

func TestMissingManagedAttachNeverCreatesShell(t *testing.T) {
	t.Parallel()
	s := &server{terminals: map[string]*terminal{}, lost: map[string]bool{"lost": true}}
	for _, id := range []string{"missing", "lost"} {
		for _, recreate := range []bool{false, true} {
			_, err := s.get(request{Backend: "ghostty", TerminalID: id, Managed: &managedTerminalReference{"connection", "generation"}, Recreate: recreate}, 80, 24)
			if !errors.Is(err, errManagedTerminalUnavailable) {
				t.Fatal(err)
			}
			if len(s.terminals) != 0 || len(s.ledger) != 0 {
				t.Fatal("managed attach created a shell")
			}
		}
	}
}

func TestManagedAttachmentRequiresExactGenerationAndOmitsLaunchOptions(t *testing.T) {
	t.Parallel()
	ref := managedTerminalReference{"connection", "generation"}
	term := &terminal{id: "terminal", managed: &ref}
	s := &server{terminals: map[string]*terminal{"terminal": term}}
	good := request{Backend: "ghostty", TerminalID: "terminal", Managed: &ref}
	if got, err := s.get(good, 80, 24); err != nil || got != term {
		t.Fatal(got, err)
	}
	for _, r := range []request{
		{Backend: "ghostty", TerminalID: "terminal"},
		{Backend: "ghostty", TerminalID: "terminal", Managed: &managedTerminalReference{"connection", "old"}},
		{Backend: "ghostty", TerminalID: "terminal", Managed: &ref, Recreate: true},
		{Backend: "ghostty", TerminalID: "terminal", Managed: &ref, Environment: map[string]string{}},
		{Backend: "ghostty", TerminalID: "terminal", Managed: &ref, Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/sh"}}},
	} {
		if _, err := s.get(r, 80, 24); err == nil {
			t.Fatal("accepted invalid managed attach")
		}
	}
}
