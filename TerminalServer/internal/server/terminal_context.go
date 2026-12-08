package server

import (
	"errors"

	"ibudo-terminal-server/internal/hostapi"
)

// Caller holds terminal.mu.
func (t *terminal) contextEvent() event {
	if t.emu == nil {
		return event{Type: "error", Message: "terminal closed"}
	}
	context, err := t.emu.Context()
	if err != nil {
		return event{Type: "error", Message: err.Error()}
	}
	response := t.event("context", nil)
	response.Context = context
	return response
}

// observeContext answers an unattached context request with the same lookup
// attach uses for existing terminals, so it never spawns a shell.
func (s *server) observeContext(r request) event {
	if !hostapi.ValidTerminalID(r.TerminalID) {
		return event{Type: "error", Message: "invalid terminalID"}
	}
	s.mu.Lock()
	target, err := s.existingTerminalLocked(r)
	// recreate only lets attach respawn a lost ID; context never recreates.
	lost := target == nil && err == nil && s.lost[r.TerminalID]
	s.mu.Unlock()
	var exited exitedError
	switch {
	case lost || errors.Is(err, errLost):
		return event{Type: "lost", TerminalID: r.TerminalID}
	case errors.As(err, &exited):
		return event{Type: "exited", TerminalID: r.TerminalID, Exited: true, ExitCode: &exited.code}
	case err != nil:
		return event{Type: "error", Message: err.Error()}
	case target == nil:
		return event{Type: "missing", TerminalID: r.TerminalID}
	}
	target.mu.Lock()
	defer target.mu.Unlock()
	if target.exited {
		return target.event("exited", nil)
	}
	return target.contextEvent()
}
