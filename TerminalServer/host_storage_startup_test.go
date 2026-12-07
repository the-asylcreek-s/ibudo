package main

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"ibudo-terminal-server/internal/hostapi"
)

func TestFreshServerStartsHostStorageWithoutGUI(t *testing.T) {
	h, err := newHostServices(t.TempDir(), "first-epoch")
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	if _, code := h.writeSessionOperation(ctx, "read", strings.NewReader("{}"), io.Discard, ""); code != "" {
		t.Errorf("read layout: %s", code)
	}
	if _, code := h.writeSnippetOperation(ctx, "list", strings.NewReader("{}"), io.Discard); code != "" {
		t.Errorf("list snippets: %s", code)
	}
	for method, payload := range map[string]string{
		"ssh.profiles.list": "{}", "activity.history": `{"limit":10}`,
	} {
		response := h.execute(ctx, hostapi.Request{Version: hostapi.Version, ID: method, Identity: &h.identity, Method: method, Payload: json.RawMessage(payload)})
		if response.Error != nil {
			t.Errorf("%s: %+v", method, response.Error)
		}
	}
}

func TestHostStorageFreshCreateAdoptsDatabaseThatAppearedBeforePublish(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "server.sqlite")
	existing := newHostStorage(t.TempDir(), false)
	ctx := context.Background()
	if err := existing.withDatabase(ctx, func(db *sql.DB) error {
		_, err := db.Exec("INSERT INTO snippets VALUES ('existing','Kept','content','2026-01-01T00:00:00Z','2026-01-01T00:00:00Z')")
		return err
	}); err != nil {
		t.Fatal(err)
	}
	storage := &hostStorage{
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
	if err := storage.withDatabase(ctx, func(db *sql.DB) error {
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

func TestHostStorageAdoptsNativeV12WithWALBackup(t *testing.T) {
	dir, path := copyV12ForStartup(t)
	const generation = "11111111-2222-3333-4444-555555555555"
	if err := os.WriteFile(path+".generation", []byte(generation), 0600); err != nil {
		t.Fatal(err)
	}
	source, err := sql.Open("sqlite3", path+"?_journal_mode=WAL&_wal_autocheckpoint=0")
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	if _, err = source.Exec("PRAGMA wal_autocheckpoint=0; INSERT INTO snippets VALUES ('wal','WAL row','content','2026-01-01T00:00:00Z','2026-01-01T00:00:00Z')"); err != nil {
		t.Fatal(err)
	}
	if info, err := os.Stat(path + "-wal"); err != nil || info.Size() == 0 {
		t.Fatalf("missing committed WAL: %v", err)
	}
	h, err := newHostServices(dir, "adopt")
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	if h.storage.generation != generation {
		t.Errorf("adoption generation = %q, want %q", h.storage.generation, generation)
	}
	if err := h.storage.withDatabase(ctx, func(db *sql.DB) error {
		checkAdoptedRows(t, db, hostStorageSchemaVersion)
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	backups, err := filepath.Glob(path + ".backup-*")
	if err != nil || len(backups) != 1 {
		t.Fatalf("backup inventory: %v, %v", backups, err)
	}
	backup, err := sql.Open("sqlite3", backups[0]+"?mode=ro")
	if err != nil {
		t.Fatal(err)
	}
	defer backup.Close()
	checkAdoptedRows(t, backup, 12)
}

func checkAdoptedRows(t *testing.T, db *sql.DB, version int) {
	t.Helper()
	for query, want := range map[string]int{
		"SELECT MAX(version) FROM schema_migrations":                                           version,
		"SELECT COUNT(*) FROM snippets WHERE id='wal' AND body='content'":                      1,
		"SELECT COUNT(*) FROM ssh_credentials WHERE id='abcdefab-cdef-abcd-efab-cdefabcdefab'": 1,
		"SELECT COUNT(*) FROM activity_events WHERE id='interop-adoption'":                     1,
	} {
		var got int
		if err := db.QueryRow(query).Scan(&got); err != nil || got != want {
			t.Errorf("%s = %d, %v; want %d", query, got, err, want)
		}
	}
}

func TestHostStorageRefusesIncompatibleNativeSchemaWithoutWrites(t *testing.T) {
	for _, tc := range []struct{ name, change, code string }{
		{"older", "DELETE FROM schema_migrations WHERE version=12", "storage_schema_too_old"},
		{"newer", "INSERT INTO schema_migrations VALUES (999,'future','2026-01-01')", "storage_schema_too_new"},
		{"bad ledger", "DELETE FROM schema_migrations WHERE version=7", "storage_invalid_ledger"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir, path := copyV12ForStartup(t)
			db, err := sql.Open("sqlite3", path)
			if err != nil {
				t.Fatal(err)
			}
			_, writeErr := db.Exec(tc.change)
			if err = errors.Join(writeErr, db.Close()); err != nil {
				t.Fatal(err)
			}
			before := readStartupFile(t, path)
			h, err := newHostServices(dir, "refusal")
			if err != nil {
				t.Fatal(err)
			}
			_, code := h.writeSessionOperation(context.Background(), "read", strings.NewReader("{}"), io.Discard, "")
			if code != tc.code {
				t.Errorf("read layout: %q, want %q", code, tc.code)
			}
			if !bytes.Equal(before, readStartupFile(t, path)) {
				t.Fatal("refused database contents changed")
			}
			inventory, err := filepath.Glob(path + ".*")
			if err != nil || len(inventory) != 0 {
				t.Fatalf("refused database sidecars: %v, %v", inventory, err)
			}
		})
	}
}

func TestHostStorageRecoversCorruptDatabaseAtOpen(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "server.sqlite")
	initial, err := newHostServices(dir, "recovery-test")
	if err != nil {
		t.Fatal(err)
	}
	old := startupLayout(t, initial)
	if old.Lineage == nil {
		t.Error("missing original generation")
	}
	for _, suffix := range []string{"", "-wal", "-shm"} {
		if err := os.WriteFile(path+suffix, []byte("corrupt"+suffix), 0600); err != nil {
			t.Fatal(err)
		}
	}
	h, err := newHostServices(dir, "recovery-test")
	if err != nil {
		t.Fatal(err)
	}
	for _, suffix := range []string{"", "-wal", "-shm"} {
		matches, err := filepath.Glob(path + suffix + ".corrupt-*")
		if err != nil || len(matches) != 1 {
			t.Fatalf("%s quarantine = %v, %v", suffix, matches, err)
		}
		// SQLite can rebuild the shared-memory WAL index during the live probe.
		if suffix != "-shm" && string(readStartupFile(t, matches[0])) != "corrupt"+suffix {
			t.Errorf("%s quarantine changed the source bytes", suffix)
		}
	}
	replacement := startupLayout(t, h)
	if old.Lineage != nil && replacement.Lineage != nil &&
		(old.Lineage.DatabaseGeneration == replacement.Lineage.DatabaseGeneration || old.SessionRevision == replacement.SessionRevision) {
		t.Fatal("replacement retained the old generation or revision")
	}
	if replacement.Lineage != nil && old.Lineage != nil {
		if _, _, code := resetSession(t, h, old.SessionRevision); code != "session_conflict" {
			t.Fatalf("pre-recovery revision was not fenced: %s", code)
		}
	}
	if err := h.storage.withDatabase(context.Background(), func(db *sql.DB) error {
		var n int
		err := db.QueryRow("SELECT COUNT(*) FROM storage_recovery_events").Scan(&n)
		if n != 1 {
			t.Errorf("recovery rows = %d", n)
		}
		return err
	}); err != nil {
		t.Error(err)
	}
}

func startupLayout(t *testing.T, h *hostServices) sessionReadResult {
	t.Helper()
	var output bytes.Buffer
	var result sessionReadResult
	if _, code := h.writeSessionOperation(context.Background(), "read", strings.NewReader(`{"includeLineage":true}`), &output, ""); code != "" {
		t.Errorf("read layout: %s", code)
	} else if err := json.Unmarshal(output.Bytes(), &result); err != nil {
		t.Fatal(err)
	}
	return result
}

func copyV12ForStartup(t *testing.T) (string, string) {
	t.Helper()
	source := os.Getenv("IBUDO_STORAGE_INTEROP_FIXTURE")
	if source == "" {
		t.Skip("requires native startup fixture")
	}
	dir := t.TempDir()
	path := filepath.Join(dir, "server.sqlite")
	if err := os.WriteFile(path, readStartupFile(t, source), 0600); err != nil {
		t.Fatal(err)
	}
	return dir, path
}

func readStartupFile(t *testing.T, path string) []byte {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func TestHostStorageFreshSchemaMatchesNativeV12(t *testing.T) {
	_, nativePath := copyV12ForStartup(t)
	// Existing installs reach the current schema by adopting native v12 and
	// running the later host migrations, so a fresh database must match that.
	adopted := openHostStorage(nativePath)
	if err := adopted.startupFailure(); err != nil {
		t.Fatal(err)
	}
	var want [][4]string
	if err := adopted.withDatabase(context.Background(), func(db *sql.DB) error {
		want = schemaDefinitions(t, db)
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	h, err := newHostServices(dir, "fresh-schema")
	if err != nil {
		t.Fatal(err)
	}
	if err := h.storage.withDatabase(context.Background(), func(db *sql.DB) error {
		got := schemaDefinitions(t, db)
		if !reflect.DeepEqual(got, want) {
			t.Errorf("fresh schema differs from adopted Swift v12: got %v, want %v", got, want)
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
}

func schemaDefinitions(t *testing.T, db *sql.DB) [][4]string {
	t.Helper()
	// Comparing intact CREATE SQL also checks column order, defaults and constraints.
	rows, err := db.Query(`SELECT type, name, tbl_name, COALESCE(sql, '')
		FROM sqlite_schema WHERE type IN ('table','index','trigger')
		ORDER BY type, name`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var definitions [][4]string
	for rows.Next() {
		var row [4]string
		if err := rows.Scan(&row[0], &row[1], &row[2], &row[3]); err != nil {
			t.Fatal(err)
		}
		definitions = append(definitions, row)
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return definitions
}

func TestHostStorageRefusesNewerLedgerInWALWithoutCheckpointing(t *testing.T) {
	dir, path := copyV12ForStartup(t)
	cmd := exec.Command(os.Args[0], "-test.run=^TestHostStorageInterruptedWriterProcess$")
	cmd.Env = append(os.Environ(), "IBUDO_HOT_JOURNAL_DB="+path, "IBUDO_TEST_ORPHAN_WAL=1")
	if output, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("write uncheckpointed schema: %v\n%s", err, output)
	}
	before := make(map[string][]byte)
	for _, suffix := range []string{"", "-wal"} {
		before[suffix] = readStartupFile(t, path+suffix)
	}
	h, err := newHostServices(dir, "refusal")
	if err != nil {
		t.Fatal(err)
	}
	if h.storage.startupError != errStorageSchemaTooNew {
		t.Errorf("WAL schema refusal = %v", h.storage.startupError)
	}
	for suffix, snapshot := range before {
		if !bytes.Equal(snapshot, readStartupFile(t, path+suffix)) {
			t.Errorf("refusal modified %s", filepath.Base(path+suffix))
		}
	}
}

func TestHostStorageRefusesReadOnlyDatabaseWithoutUpgrading(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root can write a read-only fixture")
	}
	dir, path := copyV12ForStartup(t)
	if err := os.Chmod(path, 0400); err != nil {
		t.Fatal(err)
	}
	before := readStartupFile(t, path)
	h, err := newHostServices(dir, "refusal")
	if err != nil {
		t.Fatal(err)
	}
	if h.storage.startupError != errStorageUnavailable {
		t.Errorf("startup with read-only storage = %v", h.storage.startupError)
	}
	if !bytes.Equal(before, readStartupFile(t, path)) {
		t.Error("refusal modified the database")
	}
	info, err := os.Stat(path)
	if err != nil || info.Mode().Perm() != 0400 {
		t.Fatalf("refusal changed permissions: %v, %v", info, err)
	}
	inventory, err := filepath.Glob(path + ".backup-*")
	if err != nil || len(inventory) != 0 {
		t.Fatalf("refused database backup inventory: %v, %v", inventory, err)
	}
}
