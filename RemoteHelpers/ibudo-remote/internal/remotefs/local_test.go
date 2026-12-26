package remotefs

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

func TestLocalSearchLimitedScanKeepsShallowFilesFromEverySubtree(t *testing.T) {
	directory := t.TempDir()
	for _, subtree := range []string{"a", "b"} {
		deep := filepath.Join(directory, subtree, "sub")
		if err := os.MkdirAll(deep, 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(directory, subtree, "top.txt"), nil, 0600); err != nil {
			t.Fatal(err)
		}
		for i := 0; i < 30; i++ {
			if err := os.WriteFile(filepath.Join(deep, fmt.Sprintf("deep-%02d.txt", i)), nil, 0600); err != nil {
				t.Fatal(err)
			}
		}
	}
	result, code := LocalSearch(t.Context(), directory, 10, 32, 5000)
	if code != "" {
		t.Fatal(code)
	}
	found := map[string]bool{}
	for _, record := range result.Records {
		found[record.Path] = true
	}
	for _, subtree := range []string{"a", "b"} {
		if path := filepath.Join(directory, subtree, "top.txt"); !found[path] {
			t.Fatalf("missing %s in %v", path, result.Records)
		}
	}
	if len(result.Reasons) != 1 || result.Reasons[0] != "recordCount" {
		t.Fatalf("reasons %v", result.Reasons)
	}
}

// Both LocalList and every recursive LocalSearch step use this opener.
func TestLocalDirectoryOpenRejectsFIFOReplacement(t *testing.T) {
	directory := t.TempDir()
	root, err := os.OpenRoot(directory)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	path := filepath.Join(directory, "child")
	if err := os.Mkdir(path, 0700); err != nil {
		t.Fatal(err)
	}
	if _, err := root.Stat("child"); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Mkfifo(path, 0600); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() {
		file, err := openLocalDirectory(root, "child")
		if file != nil {
			file.Close()
		}
		done <- err
	}()
	select {
	case err := <-done:
		if !errors.Is(err, syscall.ENOTDIR) {
			t.Fatalf("got %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("directory replacement blocked open")
	}
}

func TestLocalListDropsUnwantedHiddenAndNoiseNames(t *testing.T) {
	directory := t.TempDir()
	for _, name := range []string{"visible.txt", ".hidden", ".DS_Store"} {
		if err := os.WriteFile(filepath.Join(directory, name), []byte("x"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Mkdir(filepath.Join(directory, "node_modules"), 0700); err != nil {
		t.Fatal(err)
	}
	names := func(showHidden bool, noise ...string) map[string]bool {
		t.Helper()
		entries, _, limited, code := LocalList(directory, directory, showHidden, noise)
		if code != "" || limited {
			t.Fatalf("list: %s limited=%v", code, limited)
		}
		found := map[string]bool{}
		for _, entry := range entries {
			found[entry.Name] = true
		}
		return found
	}
	if got := names(false, ".DS_Store", "node_modules"); len(got) != 1 || !got["visible.txt"] {
		t.Fatalf("filtered listing = %v", got)
	}
	if got := names(true, ".DS_Store", "node_modules"); len(got) != 2 || !got[".hidden"] || got[".DS_Store"] || got["node_modules"] {
		t.Fatalf("hidden only = %v", got)
	}
	if got := names(false); len(got) != 2 || !got["node_modules"] || got[".hidden"] {
		t.Fatalf("noise only = %v", got)
	}
	if got := names(true); len(got) != 4 {
		t.Fatalf("everything = %v", got)
	}
}
