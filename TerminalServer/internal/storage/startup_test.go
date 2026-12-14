package storage

import (
	"context"
	"database/sql"
	"os"
	"path/filepath"
	"testing"
)

func TestHostStorageFreshCreateAdoptsDatabaseThatAppearedBeforePublish(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "server.sqlite")
	existing := New(t.TempDir(), false)
	ctx := context.Background()
	if err := existing.WithDatabase(ctx, func(db *sql.DB) error {
		_, err := db.Exec("INSERT INTO snippets VALUES ('existing','Kept','content','2026-01-01T00:00:00Z','2026-01-01T00:00:00Z')")
		return err
	}); err != nil {
		t.Fatal(err)
	}
	// The link shares only the main file, so the row must be checkpointed into it.
	if err := existing.Close(); err != nil {
		t.Fatal(err)
	}
	storage := &Store{
		databasePath: path,
		beforeCreatePublish: func() error {
			return os.Link(existing.databasePath, path)
		},
	}
	if err := storage.start(); err != nil {
		t.Fatal(err)
	}
	if storage.generation != existing.generation {
		t.Errorf("generation = %q, want existing %q", storage.generation, existing.generation)
	}
	if err := storage.WithDatabase(ctx, func(db *sql.DB) error {
		var title string
		if err := db.QueryRow("SELECT title FROM snippets WHERE id='existing'").Scan(&title); err != nil {
			return err
		}
		if title != "Kept" {
			t.Errorf("existing snippet title = %q", title)
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
}
