package server

import (
	"cmp"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

// errLost marks a terminal created by a previous server instance. Its process
// ended with that server, so attaching must not silently start a fresh shell.
var errLost = errors.New("terminal session was lost when the local server stopped")

// exitedError marks a terminal whose shell exited before a previous server
// stopped. The app shows the exit instead of a lost session.
type exitedError struct {
	code int
}

func (e exitedError) Error() string { return fmt.Sprintf("terminal exited with code %d", e.code) }

// ledgerEntry is one open pane's terminal. ExitCode is set once its shell
// exits and kept until the app closes the pane.
type ledgerEntry struct {
	InvalidManaged bool                   `json:"invalidManaged,omitempty"`
	Lost           bool                   `json:"lost,omitempty"`
	ID             string                 `json:"id"`
	ExitCode       *int                   `json:"exitCode,omitempty"`
	Managed        *sshConnectionSnapshot `json:"managed,omitempty"`
	Metadata       *terminalMetadata      `json:"metadata,omitempty"`
}

func (s *server) ledgerPath() string { return filepath.Join(s.dir, "terminals.json") }

// loadLedger runs once at startup: every recorded ID belonged to a previous
// server instance, so none of them can still be attached.
func (s *server) loadLedger() error {
	s.ledger, s.lost = make(map[string]*int), make(map[string]bool)
	s.invalidManaged = make(map[string]bool)
	s.terminalMetadata = make(map[string]terminalMetadata)
	s.managedLedger = make(map[string]*sshConnectionSnapshot)
	s.sshConnections = make(map[string]*sshConnection)
	entries, parseErr, err := readLedger(s.ledgerPath())
	if err != nil {
		return err
	}
	if parseErr != nil {
		// Keep the corrupt ledger for inspection. Its terminals ended with the previous owner.
		aside := fmt.Sprintf("%s.corrupt-%d", s.ledgerPath(), time.Now().Unix())
		if err := os.Rename(s.ledgerPath(), aside); err != nil {
			return fmt.Errorf("terminal ledger unreadable (%v) and could not be moved aside: %w", parseErr, err)
		}
		log.Printf("terminal ledger unreadable (%v); moved to %s", parseErr, aside)
		return nil
	}
	changed := false
	for _, entry := range entries {
		// A closed pane's connection ended with the previous server. Dropping
		// its record here keeps the ledger from growing with every connection.
		if entry.Managed != nil && entry.Managed.Closed {
			changed = true
			continue
		}
		s.ledger[entry.ID] = entry.ExitCode
		if entry.Managed != nil {
			if err := s.restoreSSHConnectionLocked(entry.ID, entry.Managed); err != nil {
				log.Printf("discarding invalid managed ledger record for terminal %q: %v", entry.ID, err)
				entry.InvalidManaged = true
				changed = true
			}
		}
		if entry.InvalidManaged {
			// Preserve a tombstone without the invalid connection metadata.
			s.invalidManaged[entry.ID] = true
			s.ledger[entry.ID] = nil
		} else if entry.Metadata != nil {
			s.terminalMetadata[entry.ID] = *entry.Metadata
		}
		if s.ledger[entry.ID] == nil {
			s.lost[entry.ID] = true
			if !entry.Lost {
				s.recordTerminalOwnerEvent(entry.ID, "lost", nil, false)
				changed = true
			}
		}
	}
	if s.host != nil && s.host.storage != nil {
		reconciled, err := s.reconcileManagedLedger(context.Background())
		if err != nil {
			log.Printf("SSH ledger reconciliation deferred: %v", err)
			s.host.sshLedgerReconcilePending = true
		}
		if reconciled {
			// Pane rows may be rewritten once the owner starts. Save the migrated
			// association before letting a viewer remove its legacy reference.
			if err := s.saveLedger(); err != nil {
				return fmt.Errorf("persist migrated SSH ledger: %w", err)
			}
			changed = false
		}
	}
	if changed {
		// Evidence persistence must not prevent the owner from starting.
		_ = s.saveLedger()
	}
	return nil
}

// readLedger separates recoverable JSON corruption from filesystem errors.
func readLedger(path string) (entries []ledgerEntry, parseErr, readErr error) {
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil, nil
	}
	if err != nil {
		return nil, nil, err
	}
	if err := json.Unmarshal(data, &entries); err != nil {
		// Ledgers written before exit codes were recorded hold bare IDs.
		var ids []string
		if json.Unmarshal(data, &ids) != nil {
			return nil, err, nil
		}
		entries = nil
		for _, id := range ids {
			entries = append(entries, ledgerEntry{ID: id})
		}
	}
	return entries, nil, nil
}

// remember, recordExit and forget require s.mu.
func (s *server) remember(id string) error {
	if s.ledger == nil {
		s.ledger = make(map[string]*int)
	}
	previous, existed := s.ledger[id]
	s.ledger[id] = nil
	if err := s.saveLedger(); err != nil {
		if existed {
			s.ledger[id] = previous
		} else {
			delete(s.ledger, id)
		}
		return fmt.Errorf("record terminal: %w", err)
	}
	return nil
}

func (s *server) recordExit(id string, code int) {
	// A pane closed while its shell was exiting is already forgotten.
	if _, ok := s.ledger[id]; !ok {
		return
	}
	s.ledger[id] = &code
	// A failed write leaves the entry running, so a restart reports it lost.
	if err := s.saveLedger(); err != nil {
		log.Printf("terminal ledger write failed: %v", err)
	}
}

func (s *server) forget(id string) {
	delete(s.lost, id)
	delete(s.terminalMetadata, id)
	delete(s.programStatus, id)
	delete(s.invalidManaged, id)
	if _, ok := s.ledger[id]; ok {
		delete(s.ledger, id)
		// A stale entry only makes a closed ID report lost later, never respawn.
		if err := s.saveLedger(); err != nil {
			log.Printf("terminal ledger write failed: %v", err)
		}
	}
}

// How long a title or cwd report may wait before it reaches disk, and the window
// in which reports share one session invalidation. A per-server field overrides
// each, so tests need not wait.
const (
	defaultMetadataFlushDelay      = 750 * time.Millisecond
	defaultMetadataInvalidateDelay = 75 * time.Millisecond
)

// ledgerState is the ledger's disk bookkeeping. Lifecycle mutations (remember,
// recordExit, forget, SSH state) write synchronously through saveLedger.
// Metadata reports only mark the ledger dirty; one background flush writes them,
// outside s.mu. Versions are taken under s.mu and checked under writeMu, so a
// slower write of an older snapshot can never replace a newer one.
type ledgerState struct {
	version      uint64 // guarded by server.mu
	dirty        bool   // guarded by server.mu: metadata changed since the last write
	flushPending bool   // guarded by server.mu: a flush timer is armed
	flushDelay   time.Duration
	flushes      atomic.Int64 // completed writes, for tests

	writeMu sync.Mutex
	written uint64 // guarded by writeMu

	invalidatePending bool // guarded by server.mu
	invalidateArmed   bool // guarded by server.mu
	invalidateDelay   time.Duration

	// writeHook, when set, runs inside a write once it holds writeMu.
	writeHook func()
}

func (s *server) ledgerSnapshotLocked() []byte {
	entries := make([]ledgerEntry, 0, len(s.ledger))
	for id, code := range s.ledger {
		entry := ledgerEntry{ID: id, Lost: s.lost[id], ExitCode: code, Managed: s.managedLedger[id], InvalidManaged: s.invalidManaged[id]}
		if metadata, ok := s.terminalMetadata[id]; ok {
			entry.Metadata = &metadata
		}
		entries = append(entries, entry)
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].ID < entries[j].ID })
	data, _ := json.Marshal(entries)
	return data
}

// saveLedger writes the ledger before returning. It requires s.mu, which it
// holds through the write, and covers any pending metadata flush.
func (s *server) saveLedger() error {
	if s.dir == "" {
		return nil
	}
	s.persist.version++
	if err := s.writeLedger(s.ledgerPath(), s.persist.version, s.ledgerSnapshotLocked()); err != nil {
		return err
	}
	s.persist.dirty = false
	return nil
}

// markMetadataDirtyLocked schedules the one flush that covers every report
// made before it fires. Requires s.mu.
func (s *server) markMetadataDirtyLocked() {
	if s.dir == "" {
		return
	}
	s.persist.dirty = true
	if s.persist.flushPending {
		return
	}
	s.persist.flushPending = true
	delay := cmp.Or(s.persist.flushDelay, defaultMetadataFlushDelay)
	time.AfterFunc(delay, s.flushMetadataLedger)
}

// flushMetadataLedger snapshots under s.mu and writes without it, so terminal
// output, attaches and session reads never wait on an fsync for a title.
func (s *server) flushMetadataLedger() {
	s.mu.Lock()
	s.persist.flushPending = false
	if !s.persist.dirty || s.dir == "" {
		s.mu.Unlock()
		return
	}
	s.persist.dirty = false
	s.persist.version++
	path, version, data := s.ledgerPath(), s.persist.version, s.ledgerSnapshotLocked()
	s.mu.Unlock()
	if err := s.writeLedger(path, version, data); err != nil {
		log.Printf("terminal metadata ledger write failed: %v", err)
		s.mu.Lock()
		// The next report or lifecycle write retries.
		s.persist.dirty = true
		s.mu.Unlock()
	}
}

// drainLedger is the graceful-stop flush: it writes pending metadata and waits
// out a flush already in flight. Requires s.mu.
func (s *server) drainLedger() {
	if s.persist.dirty {
		if err := s.saveLedger(); err != nil {
			log.Printf("terminal ledger write failed: %v", err)
		}
	}
	// Locking and unlocking waits out a flush that is already writing.
	s.persist.writeMu.Lock()
	s.persist.writeMu.Unlock()
}

// invalidateMetadataLocked wakes session streams for a metadata change. The first
// report wakes them at once; reports in the next window share one more wake.
// Requires s.mu.
func (s *server) invalidateMetadataLocked() {
	if s.persist.invalidateArmed {
		s.persist.invalidatePending = true
		return
	}
	s.persist.invalidateArmed = true
	s.host.invalidate(hostapi.DomainSession)
	time.AfterFunc(cmp.Or(s.persist.invalidateDelay, defaultMetadataInvalidateDelay), s.metadataInvalidateWindowEnded)
}

func (s *server) metadataInvalidateWindowEnded() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.persist.invalidateArmed = false
	if s.persist.invalidatePending {
		s.persist.invalidatePending = false
		s.invalidateMetadataLocked()
	}
}

// writeLedger replaces the file with data unless a newer version is already on
// disk.
func (s *server) writeLedger(path string, version uint64, data []byte) error {
	s.persist.writeMu.Lock()
	defer s.persist.writeMu.Unlock()
	if version < s.persist.written {
		return nil
	}
	if s.persist.writeHook != nil {
		s.persist.writeHook()
	}
	if err := replaceLedgerFile(path, data); err != nil {
		return err
	}
	s.persist.written = version
	s.persist.flushes.Add(1)
	return nil
}

func replaceLedgerFile(path string, data []byte) error {
	temp := path + ".tmp"
	file, err := os.OpenFile(temp, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0600)
	if err != nil {
		return err
	}
	_, err = file.Write(data)
	if err == nil {
		// File.Sync is F_FULLFSYNC on Darwin; plain fsync is enough here and holds s.mu far shorter.
		err = syscall.Fsync(int(file.Fd()))
	}
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	return os.Rename(temp, path)
}

// Read every pane before pruning. An unavailable database cannot establish that
// an old connection is unreferenced.
func (s *server) reconcileManagedLedger(ctx context.Context) (bool, error) {
	if len(s.managedLedger) == 0 {
		return false, nil
	}
	var panes []sessionPaneTab
	err := s.host.storage.WithReadDatabase(ctx, func(db *sql.DB) error {
		tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		if err != nil {
			return err
		}
		defer tx.Rollback()
		panes, err = sessionRows(ctx, tx,
			"SELECT id, payload FROM session_pane_tabs WHERE kind = 'sshTerminal'",
			func(row *sessionPaneTab) []any { return []any{&row.ID, &row.Payload} })
		return err
	})
	if err != nil {
		return false, err
	}
	unreadablePane := false
	referenced := make(map[string]bool, len(panes))
	legacy := make(map[string]legacySSHPane, len(panes))
	for _, pane := range panes {
		var payload struct {
			Context legacySSHPane `json:"sshTerminalContext"`
		}
		referenced[pane.ID] = true
		if err := json.Unmarshal([]byte(pane.Payload), &payload); err != nil {
			unreadablePane = true
			continue
		}
		legacy[pane.ID] = payload.Context
	}
	changed := false
	for _, pane := range panes {
		context := legacy[pane.ID]
		if s.sshConnectionForPaneLocked(pane.ID) == nil {
			for _, snapshot := range s.managedLedger {
				if snapshot.PaneID != "" {
					continue
				}
				if context.matches(snapshot.Resource) {
					snapshot.PaneID = pane.ID
					changed = true
					s.host.wakeSSHRows()
					break
				}
			}
		}
	}
	for terminalID, snapshot := range s.managedLedger {
		context := legacy[snapshot.PaneID]
		legacyClose := context.ClosePending && context.matches(snapshot.Resource)
		if snapshot.Resource.Owner.Epoch == s.host.identity.Epoch || !snapshot.isDown() ||
			(referenced[snapshot.PaneID] && !legacyClose) ||
			(snapshot.PaneID == "" && unreadablePane) {
			continue
		}
		delete(s.managedLedger, terminalID)
		delete(s.sshConnections, snapshot.Resource.ConnectionID)
		delete(s.ledger, terminalID)
		delete(s.lost, terminalID)
		delete(s.terminalMetadata, terminalID)
		delete(s.programStatus, terminalID)
		changed = true
	}
	return changed, nil
}

type legacySSHPane struct {
	sessionResetSSHContext
	ClosePending bool `json:"closePending"`
}

func (pane legacySSHPane) matches(resource sshConnectionResource) bool {
	if ref := pane.ServerResource; ref != nil {
		return ref.Owner == resource.Owner && ref.ConnectionID == resource.ConnectionID &&
			ref.Generation == resource.Generation && ref.TerminalID == resource.TerminalID
	}
	pending := pane.PendingServerConnection
	return pending != nil && pending.OperationID != "" &&
		pending.Owner == resource.Owner && pending.OperationID == resource.OperationID
}

// Requires sessionMu. A storage recovery must migrate bindings before a client
// reads or rewrites the legacy session rows.
func (h *hostServices) reconcilePendingSSHLedger(ctx context.Context) error {
	if !h.sshLedgerReconcilePending {
		return nil
	}
	s := h.owner
	s.mu.Lock()
	defer s.mu.Unlock()
	if _, err := s.reconcileManagedLedger(ctx); err != nil {
		return err
	}
	if err := s.saveLedger(); err != nil {
		return err
	}
	h.sshLedgerReconcilePending = false
	h.invalidate(hostapi.DomainSSHConnections)
	h.wakeSSHRows()
	return nil
}
