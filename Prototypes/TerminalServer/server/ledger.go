package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"sort"
)

// errLost marks a terminal created by a previous server instance. Its process
// ended with that server, so attaching must not silently start a fresh shell.
var errLost = errors.New("terminal session was lost when the local server stopped")

func (s *server) ledgerPath() string { return filepath.Join(s.dir, "terminals.json") }

// loadLedger runs once at startup: every recorded ID belonged to a previous
// server instance, so none of them can still be attached.
func (s *server) loadLedger() error {
	s.ledger, s.lost = make(map[string]bool), make(map[string]bool)
	data, err := os.ReadFile(s.ledgerPath())
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	var ids []string
	if err := json.Unmarshal(data, &ids); err != nil {
		return err
	}
	for _, id := range ids {
		s.ledger[id], s.lost[id] = true, true
	}
	return nil
}

// remember and forget require s.mu.
func (s *server) remember(id string) error {
	if s.ledger == nil {
		s.ledger = make(map[string]bool)
	}
	s.ledger[id] = true
	if err := s.saveLedger(); err != nil {
		delete(s.ledger, id)
		return fmt.Errorf("record terminal: %w", err)
	}
	return nil
}

func (s *server) forget(id string) {
	delete(s.lost, id)
	if s.ledger[id] {
		delete(s.ledger, id)
		// A stale entry only makes a closed ID report lost later, never respawn.
		if err := s.saveLedger(); err != nil {
			log.Printf("terminal ledger write failed: %v", err)
		}
	}
}

func (s *server) saveLedger() error {
	if s.dir == "" {
		return nil
	}
	ids := make([]string, 0, len(s.ledger))
	for id := range s.ledger {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	data, _ := json.Marshal(ids)
	temp := s.ledgerPath() + ".tmp"
	if err := os.WriteFile(temp, data, 0600); err != nil {
		return err
	}
	return os.Rename(temp, s.ledgerPath())
}
