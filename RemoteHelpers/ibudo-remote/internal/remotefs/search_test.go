package remotefs

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestSearchMatchesFilesWithinRoot(t *testing.T) {
	root := t.TempDir()
	outside := t.TempDir()
	for _, name := range []string{"src/NeedleFile.swift", "src/other", ".git/Needle.swift", "node_modules/Needle.swift", ".hidden/Needle.swift"} {
		writeSearchFile(t, filepath.Join(root, name))
	}
	writeSearchFile(t, filepath.Join(outside, "NeedleOutside.swift"))
	if err := os.Symlink(outside, filepath.Join(root, "escape")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(outside, "NeedleOutside.swift"), filepath.Join(root, "NeedleLink.swift")); err != nil {
		t.Fatal(err)
	}
	payload, _ := json.Marshal(map[string]string{"method": "fs.search", "root": root, "path": root, "query": "NDLF swft"})
	data, code := executeForTest(payload)
	var result searchResult
	if code != "" || json.Unmarshal(data, &result) != nil || result.Limited ||
		len(result.Paths) != 1 || result.Paths[0] != filepath.Join(root, "src/NeedleFile.swift") {
		t.Fatalf("search response %s: %s", code, data)
	}
	for _, bad := range []string{outside, filepath.Join(root, "escape")} {
		payload, _ = json.Marshal(map[string]string{"method": "fs.search", "root": root, "path": bad, "query": "needle"})
		if _, code := executeForTest(payload); code != "invalid_path" {
			t.Fatalf("accepted a path other than root: %q", code)
		}
	}
}

func TestSearchLimitsAndCancellation(t *testing.T) {
	absolute := t.TempDir()
	for _, name := range []string{"needle-a", "needle-b", "sub/needle-c", "sub/deep/needle-d"} {
		writeSearchFile(t, filepath.Join(absolute, name))
	}
	root, err := os.OpenRoot(absolute)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	tests := []struct {
		name     string
		limits   searchLimits
		maxFound int
	}{
		{"entries", searchLimits{1, 50, 10, time.Second}, 1},
		{"matches", searchLimits{100, 1, 10, time.Second}, 1},
		{"depth", searchLimits{100, 50, 1, time.Second}, 3},
		{"time", searchLimits{100, 50, 10, 0}, 0},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			result, err := search(context.Background(), root, absolute, "needle", tt.limits)
			if err != nil || !result.Limited || len(result.Paths) > tt.maxFound {
				t.Fatalf("expected a limited response: %+v, %v", result, err)
			}
		})
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := search(ctx, root, absolute, "needle", remoteSearchLimits); !errors.Is(err, context.Canceled) {
		t.Fatalf("expected cancellation, got %v", err)
	}
}

func TestSearchLimitedScanFindsShallowMatchesInEverySubtree(t *testing.T) {
	absolute := t.TempDir()
	for _, subtree := range []string{"a", "b"} {
		writeSearchFile(t, filepath.Join(absolute, subtree, "needle-"+subtree))
		for i := 0; i < 30; i++ {
			writeSearchFile(t, filepath.Join(absolute, subtree, "deep", fmt.Sprintf("x-%02d", i)))
		}
	}
	root, err := os.OpenRoot(absolute)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	result, err := search(context.Background(), root, absolute, "needle", searchLimits{10, 50, 10, time.Second})
	if err != nil || !result.Limited || len(result.Paths) != 2 {
		t.Fatalf("expected both shallow matches from a limited scan: %+v, %v", result, err)
	}
}

func writeSearchFile(t *testing.T, path string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, nil, 0600); err != nil {
		t.Fatal(err)
	}
}
