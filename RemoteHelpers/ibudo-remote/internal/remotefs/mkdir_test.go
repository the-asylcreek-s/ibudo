package remotefs

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestMkdirCreatesOneFolderAndNamesEveryOtherOutcome(t *testing.T) {
	t.Parallel()
	root := realTempDir(t)
	file := filepath.Join(root, "file")
	if err := os.WriteFile(file, nil, 0600); err != nil {
		t.Fatal(err)
	}
	folder := filepath.Join(root, "folder")
	if err := os.Mkdir(folder, 0700); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(root, "link")
	if err := os.Symlink(folder, link); err != nil {
		t.Fatal(err)
	}
	readOnly := filepath.Join(root, "readOnly")
	if err := os.Mkdir(readOnly, 0500); err != nil {
		t.Fatal(err)
	}
	mkdir := func(t *testing.T, name string) ([]byte, string) {
		t.Helper()
		payload, err := json.Marshal(map[string]any{"method": "fs.mkdir", "root": "/", "path": name})
		if err != nil {
			t.Fatal(err)
		}
		return ExecuteContext(context.Background(), payload)
	}
	// In order: the last case follows the link to reach the folder.
	for _, test := range []struct{ name, path, code string }{
		{"created", filepath.Join(root, "new"), ""},
		{"existing folder", folder, "exists"},
		{"existing file", file, "not_directory"},
		{"link to a folder", link, "not_directory"},
		{"missing parent", filepath.Join(root, "missing", "new"), "not_found"},
		{"file as parent", filepath.Join(file, "new"), "not_directory"},
		{"whole disk", "/", "invalid_path"},
		{"read-only parent", filepath.Join(readOnly, "new"), "permission_denied"},
		{"linked parent", filepath.Join(link, "new"), ""},
	} {
		t.Run(test.name, func(t *testing.T) {
			if test.name == "read-only parent" && os.Geteuid() == 0 {
				t.Skip("root ignores folder permissions")
			}
			value, code := mkdir(t, test.path)
			if code != test.code {
				t.Fatalf("code %q, want %q", code, test.code)
			}
			if code != "" {
				return
			}
			var made Metadata
			if err := json.Unmarshal(value, &made); err != nil || made.Kind != "directory" {
				t.Fatalf("%s %v", value, err)
			}
			if info, err := os.Lstat(test.path); err != nil || !info.IsDir() {
				t.Fatal("folder was not created", err)
			}
		})
	}
}
