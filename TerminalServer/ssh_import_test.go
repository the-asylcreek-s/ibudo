package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

func TestSSHImportMatchesNativePreviews(t *testing.T) {
	path := os.Getenv("IBUDO_SSH_IMPORT_FIXTURE")
	if path == "" {
		t.Skip("IBUDO_SSH_IMPORT_FIXTURE not exported")
	}
	data, err := os.ReadFile(filepath.Join(path, "previews.json"))
	if err != nil {
		t.Fatal(err)
	}
	var fixtures map[string]struct {
		Root    string
		Preview json.RawMessage
	}
	if err = json.Unmarshal(data, &fixtures); err != nil {
		t.Fatal(err)
	}
	home, err := os.UserHomeDir()
	if err != nil {
		t.Fatal(err)
	}
	for name, fixture := range fixtures {
		t.Run(name, func(t *testing.T) {
			result := previewSSHImport(context.Background(), fixture.Root, home)
			actual, err := json.Marshal(result)
			if err != nil {
				t.Fatal(err)
			}
			var a, b any
			if json.Unmarshal(actual, &a) != nil || json.Unmarshal(fixture.Preview, &b) != nil {
				t.Fatal("invalid preview JSON")
			}
			if !reflect.DeepEqual(a, b) {
				t.Errorf("preview differs\nactual %s\nnative %s", actual, fixture.Preview)
			}
		})
	}
}

func TestSSHImportRejectsOversizedRootAndCancelsWithoutPartialPreview(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config")
	file, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	if err = file.Truncate(8*1024*1024 + 1); err != nil {
		t.Fatal(err)
	}
	if err = file.Close(); err != nil {
		t.Fatal(err)
	}
	preview := previewSSHImport(context.Background(), path, t.TempDir())
	if preview.RootFailure != "resource_limit_exceeded" || len(preview.Outcomes) != 0 {
		t.Fatal("oversized root was partially imported")
	}
	if err = os.WriteFile(path, []byte("Host accepted\n"), 0600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	preview = previewSSHImport(ctx, path, t.TempDir())
	if preview.RootFailure != "" || len(preview.Outcomes) != 0 {
		t.Fatal("cancelled preview retained results")
	}
}
