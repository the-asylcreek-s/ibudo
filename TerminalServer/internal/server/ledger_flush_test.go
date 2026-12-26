package server

import (
	"fmt"
	"os/exec"
	"sync"
	"testing"
	"time"
)

func metadataServer(t testing.TB) (*server, *terminal) {
	t.Helper()
	s := &server{
		dir: t.TempDir(), hostHome: t.TempDir(),
		terminals: map[string]*terminal{}, ledger: map[string]*int{"t1": nil},
		terminalMetadata: map[string]terminalMetadata{},
		host:             &hostServices{changed: make(chan struct{})},
	}
	s.persist.flushDelay = 20 * time.Millisecond
	s.persist.invalidateDelay = 20 * time.Millisecond
	term := &terminal{id: "t1", cmd: &exec.Cmd{Dir: s.dir}}
	s.terminals["t1"] = term
	return s, term
}

func reportTitle(s *server, term *terminal, title string) {
	s.recordTerminalMetadata(term, terminalMetadata{Title: title}, true)
}

func ledgerEntries(t testing.TB, s *server) map[string]ledgerEntry {
	t.Helper()
	entries, parseErr, err := readLedger(s.ledgerPath())
	if parseErr != nil || err != nil {
		t.Fatal(parseErr, err)
	}
	byID := map[string]ledgerEntry{}
	for _, entry := range entries {
		byID[entry.ID] = entry
	}
	return byID
}

func waitUntil(t testing.TB, what string, condition func() bool) {
	t.Helper()
	for deadline := time.Now().Add(5 * time.Second); !condition(); time.Sleep(2 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("timed out waiting for", what)
		}
	}
}

func TestMetadataBurstSharesOneLedgerWrite(t *testing.T) {
	t.Parallel()
	s, term := metadataServer(t)
	s.persist.flushDelay = 100 * time.Millisecond
	for i := range 100 {
		reportTitle(s, term, fmt.Sprint("title ", i))
	}
	if writes := s.persist.flushes.Load(); writes != 0 {
		t.Fatalf("%d fsyncs on the report path", writes)
	}
	waitUntil(t, "metadata flush", func() bool { return s.persist.flushes.Load() > 0 })
	if writes := s.persist.flushes.Load(); writes > 2 {
		t.Fatalf("100 reports took %d ledger writes", writes)
	}
	if got := ledgerEntries(t, s)["t1"].Metadata; got == nil || got.Title != "title 99" {
		t.Fatalf("flushed metadata = %+v", got)
	}
}

func TestMetadataFlushDoesNotHoldServerLock(t *testing.T) {
	t.Parallel()
	s, term := metadataServer(t)
	started, release := make(chan struct{}), make(chan struct{})
	var once sync.Once
	s.persist.writeHook = func() {
		once.Do(func() { close(started) })
		<-release
	}
	reportTitle(s, term, "first")
	select {
	case <-started:
	case <-time.After(5 * time.Second):
		t.Fatal("flush never started")
	}
	// The write is in progress. The server must stay usable, reports included.
	// Other work may hold the lock for a moment, so wait for it rather than TryLock.
	locked := make(chan struct{})
	go func() {
		s.mu.Lock()
		s.mu.Unlock()
		close(locked)
	}()
	select {
	case <-locked:
	case <-time.After(5 * time.Second):
		t.Fatal("server lock held during the ledger write")
	}
	reportTitle(s, term, "second")
	close(release)
	waitUntil(t, "second flush", func() bool { return s.persist.flushes.Load() == 2 })
	if got := ledgerEntries(t, s)["t1"].Metadata; got == nil || got.Title != "second" {
		t.Fatalf("flushed metadata = %+v", got)
	}
}

func TestLifecycleLedgerWritesStaySynchronous(t *testing.T) {
	t.Parallel()
	s, term := metadataServer(t)
	s.persist.flushDelay = time.Hour
	reportTitle(s, term, "pending")

	s.mu.Lock()
	err := s.remember("t2")
	s.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	entries := ledgerEntries(t, s)
	if _, ok := entries["t2"]; !ok {
		t.Fatalf("remember returned before the ledger held it: %v", entries)
	}
	if got := entries["t1"].Metadata; got == nil || got.Title != "pending" {
		t.Fatalf("a lifecycle write must carry pending metadata: %+v", got)
	}

	s.mu.Lock()
	s.recordExit("t2", 3)
	s.mu.Unlock()
	if code := ledgerEntries(t, s)["t2"].ExitCode; code == nil || *code != 3 {
		t.Fatalf("recordExit not durable: %v", code)
	}
	s.mu.Lock()
	s.forget("t2")
	s.mu.Unlock()
	if _, ok := ledgerEntries(t, s)["t2"]; ok {
		t.Fatal("forget not durable")
	}
}

func TestStaleMetadataSnapshotNeverReplacesNewerLifecycleState(t *testing.T) {
	t.Parallel()
	s, term := metadataServer(t)
	s.persist.flushDelay = time.Hour
	reportTitle(s, term, "old")

	// A flush has snapshotted but not written yet.
	s.mu.Lock()
	s.persist.version++
	staleVersion, stale := s.persist.version, s.ledgerSnapshotLocked()
	s.persist.dirty = false
	// A lifecycle write lands first.
	if err := s.remember("t2"); err != nil {
		t.Fatal(err)
	}
	s.mu.Unlock()
	writes := s.persist.flushes.Load()

	if err := s.writeLedger(s.ledgerPath(), staleVersion, stale); err != nil {
		t.Fatal(err)
	}
	if _, ok := ledgerEntries(t, s)["t2"]; !ok {
		t.Fatal("stale snapshot overwrote the newer lifecycle write")
	}
	if s.persist.flushes.Load() != writes {
		t.Fatal("stale snapshot was written")
	}
}

func TestShutdownDrainsPendingMetadata(t *testing.T) {
	t.Parallel()
	s, term := metadataServer(t)
	s.persist.flushDelay = time.Hour
	reportTitle(s, term, "before stop")
	if len(ledgerEntries(t, s)) != 0 {
		t.Fatal("the ledger was written before the flush")
	}
	s.mu.Lock()
	s.drainLedger()
	s.mu.Unlock()
	if got := ledgerEntries(t, s)["t1"].Metadata; got == nil || got.Title != "before stop" {
		t.Fatalf("drained metadata = %+v", got)
	}
}

func TestMetadataInvalidationsShareAWindow(t *testing.T) {
	t.Parallel()
	s, term := metadataServer(t)
	s.persist.invalidateDelay = 40 * time.Millisecond
	before := s.host.currentRevision()
	for i := range 50 {
		reportTitle(s, term, fmt.Sprint("spinner ", i))
	}
	if got := s.host.currentRevision() - before; got != 1 {
		t.Fatalf("%d wakes before the window ends, want the one leading wake", got)
	}
	waitUntil(t, "window to close", func() bool {
		s.mu.Lock()
		defer s.mu.Unlock()
		return !s.persist.invalidateArmed
	})
	if got := s.host.currentRevision() - before; got != 2 {
		t.Fatalf("%d wakes for 50 reports, want a leading and a trailing one", got)
	}
}

// BenchmarkTerminalMetadataBurst is the cost to the report path, which holds
// the server lock, of a spinner's 100 title changes.
func BenchmarkTerminalMetadataBurst(b *testing.B) {
	s, term := metadataServer(b)
	s.persist.flushDelay = 10 * time.Millisecond
	b.ResetTimer()
	for i := range b.N {
		for j := range 100 {
			reportTitle(s, term, fmt.Sprint("title ", i, "/", j))
		}
	}
}
