package server

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"testing"
)

type indexRecordWire struct {
	P string  `json:"p"`
	K string  `json:"k"`
	S int64   `json:"s"`
	M float64 `json:"m"`
}

// The wire contract of files.index.open, files.page and files.index.changes.
func TestHostFilesIndexOpenAndChanges(t *testing.T) {
	t.Parallel()
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	for rel, content := range map[string]string{"a.txt": "one", "dir/b.txt": "two", ".hidden": "x", "node_modules/p.js": "x"} {
		path := filepath.Join(root, rel)
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	data, code := filesCall(t, "files.index.open", map[string]any{"root": root, "noise": []string{"node_modules"}})
	if code != "" {
		t.Fatal(code)
	}
	var opened struct {
		Generation string
		Cursor     uint64
		Token      string
		Pages      int
		Total      int
		Limited    []string
		Watching   bool
	}
	if err := json.Unmarshal(data, &opened); err != nil {
		t.Fatal(err)
	}
	if opened.Generation == "" || opened.Total != 3 || opened.Pages != 1 || !opened.Watching || opened.Limited == nil || len(opened.Limited) != 0 {
		t.Fatalf("open reply %s", data)
	}
	data, code = filesCall(t, "files.page", map[string]any{"root": root, "token": opened.Token, "page": 0})
	if code != "" {
		t.Fatal(code)
	}
	var records []indexRecordWire
	if err := json.Unmarshal(data, &records); err != nil {
		t.Fatal(err)
	}
	var paths []string
	for _, record := range records {
		paths = append(paths, record.P+":"+record.K)
	}
	slices.Sort(paths)
	if want := []string{"a.txt:file", "dir/b.txt:file", "dir:directory"}; !slices.Equal(paths, want) {
		t.Fatalf("records %v, want %v (relative paths, hidden and noise left out)", paths, want)
	}

	if err := os.WriteFile(filepath.Join(root, "dir", "new.txt"), []byte("n"), 0o600); err != nil {
		t.Fatal(err)
	}
	var changes struct {
		Generation string
		Cursor     uint64
		Reset      bool
		Upserts    []indexRecordWire
		Removes    []string
		Limited    []string
	}
	for cursor := opened.Cursor; len(changes.Upserts) == 0; cursor = changes.Cursor {
		data, code = filesCall(t, "files.index.changes", map[string]any{"root": root, "generation": opened.Generation, "cursor": cursor})
		if code != "" {
			t.Fatal(code)
		}
		changes.Upserts, changes.Removes = nil, nil
		if err := json.Unmarshal(data, &changes); err != nil {
			t.Fatal(err)
		}
		if changes.Reset || changes.Generation != opened.Generation {
			t.Fatalf("unexpected reset: %s", data)
		}
	}
	// The file arrives, and perhaps its folder with a new date; nothing else.
	var created *indexRecordWire
	for i, record := range changes.Upserts {
		switch {
		case record.P == "dir/new.txt":
			created = &changes.Upserts[i]
		case record.P != "dir" || record.K != "directory":
			t.Fatalf("unexpected upsert %+v in %s", record, data)
		}
	}
	if created == nil || created.K != "file" || created.S != 1 || changes.Cursor <= opened.Cursor || len(changes.Removes) != 0 {
		t.Fatalf("changes %s", data)
	}
	var raw map[string]json.RawMessage
	_ = json.Unmarshal(data, &raw)
	if string(raw["removes"]) != "[]" {
		t.Fatalf("removes should be an empty list, not %s", raw["removes"])
	}

	// An unknown generation, whether after a restart or an eviction, asks the client to open again.
	data, code = filesCall(t, "files.index.changes", map[string]any{"root": root, "generation": "other", "cursor": 0})
	var reset struct{ Reset bool }
	_ = json.Unmarshal(data, &reset)
	if code != "" || !reset.Reset {
		t.Fatalf("unknown generation: %s %s", code, data)
	}
}

func TestHostFilesIndexRefusals(t *testing.T) {
	t.Parallel()
	if _, code := filesCall(t, "files.index.open", map[string]any{"root": "/"}); code != "too_broad" {
		t.Fatalf("/ gave %q", code)
	}
	if _, code := filesCall(t, "files.index.open", map[string]any{"root": filepath.Join(t.TempDir(), "missing")}); code == "" {
		t.Fatal("a missing root should fail")
	}
	if _, code := filesCall(t, "files.index.changes", map[string]any{"root": t.TempDir(), "generation": "g"}); code != "invalid_request" {
		t.Fatalf("a missing cursor gave %q", code)
	}
}
