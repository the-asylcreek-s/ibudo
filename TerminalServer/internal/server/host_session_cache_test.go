package server

import (
	"context"
	"database/sql"
	"reflect"
	"testing"
)

func freshSessionRows(t *testing.T, h *hostServices) sessionSnapshot {
	t.Helper()
	var rows sessionSnapshot
	err := h.storage.WithDatabase(context.Background(), func(db *sql.DB) error {
		tx, err := db.BeginTx(context.Background(), nil)
		if err != nil {
			return err
		}
		defer tx.Rollback()
		rows, err = readSessionSnapshot(context.Background(), tx)
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	return rows
}

// assertSessionCacheMatchesDatabase compares the cached rows and the revision of
// the last batch with what a fresh load of the database gives.
func assertSessionCacheMatchesDatabase(t *testing.T, h *hostServices, step string) {
	t.Helper()
	h.sessionMu.Lock()
	cache, counter := h.sessionCache, h.sessionCounter
	h.sessionMu.Unlock()
	if cache == nil {
		t.Fatalf("%s: no cache after a commit", step)
	}
	fresh := freshSessionRows(t, h)
	if !reflect.DeepEqual(cache.snapshot, fresh) {
		t.Fatalf("%s: cached rows differ from the database\ncached: %+v\nfresh:  %+v", step, cache.snapshot, fresh)
	}
	want, err := h.sessionRevision(h.storage.Generation(), fresh, counter)
	if err != nil {
		t.Fatal(err)
	}
	batches, err := h.sessionBatchesAfter(counter - 1)
	if err != nil || len(batches) == 0 {
		t.Fatal(step, err)
	}
	if got := batches[len(batches)-1].SessionRevision; got != want {
		t.Fatalf("%s: batch revision %s, fresh load gives %s", step, got, want)
	}
}

func TestSessionCacheTracksCommitsLikeAFreshLoad(t *testing.T) {
	t.Parallel()
	h, _ := seededSessionHost(t)
	for _, step := range []struct{ id, operation, arguments string }{
		{"rename-pane", "pane.rename", renameArguments("p2", "build")},
		{"rename-tab", "tab.rename", `{"workspaceTabID":"t2","title":"logs"}`},
		{"rename-workspace", "workspace.rename", `{"workspaceID":"ws","name":"main"}`},
		{"reorder-tabs", "tab.reorder", `{"workspaceTabID":"t2","beforeWorkspaceTabID":"t1"}`},
		{"clear-pane-title", "pane.clear_title", `{"paneID":"p2"}`},
	} {
		if _, code := runCommand(h, step.id, step.operation, step.arguments); code != "" {
			t.Fatal(step.id, code)
		}
		assertSessionCacheMatchesDatabase(t, h, step.id)
	}
}

func TestSessionReadHealsADivergedCache(t *testing.T) {
	t.Parallel()
	h, _ := seededSessionHost(t)
	if _, code := runCommand(h, "warm", "pane.rename", renameArguments("p1", "one")); code != "" {
		t.Fatal(code)
	}
	// Something wrote the database behind the cache.
	h.sessionMu.Lock()
	h.sessionCache.snapshot.PaneTabs = h.sessionCache.snapshot.PaneTabs[:1]
	h.sessionMu.Unlock()
	sessionRead(t, h)
	if _, code := runCommand(h, "after-read", "pane.rename", renameArguments("p2", "two")); code != "" {
		t.Fatal(code)
	}
	assertSessionCacheMatchesDatabase(t, h, "after-read")
}

func TestSessionResetDropsTheCache(t *testing.T) {
	t.Parallel()
	h, read := seededSessionHost(t)
	if _, _, code := resetSession(t, h, read.SessionRevision); code != "" {
		t.Fatal(code)
	}
	h.sessionMu.Lock()
	cache := h.sessionCache
	h.sessionMu.Unlock()
	if cache != nil {
		t.Fatalf("a reset left %+v cached", cache.snapshot)
	}
	if _, code := runCommand(h, "after-reset", "session.bootstrap", "{}"); code != "" {
		t.Fatal(code)
	}
	assertSessionCacheMatchesDatabase(t, h, "after-reset")
}

func TestSessionCacheFromAnotherGenerationIsNotUsed(t *testing.T) {
	t.Parallel()
	h, _ := seededSessionHost(t)
	if _, code := runCommand(h, "warm", "pane.rename", renameArguments("p1", "one")); code != "" {
		t.Fatal(code)
	}
	h.sessionMu.Lock()
	h.sessionCache = &sessionCache{generation: "another", snapshot: sessionSnapshot{}}
	h.sessionMu.Unlock()
	if _, code := runCommand(h, "next", "pane.rename", renameArguments("p2", "two")); code != "" {
		t.Fatal(code)
	}
	assertSessionCacheMatchesDatabase(t, h, "next")
}
