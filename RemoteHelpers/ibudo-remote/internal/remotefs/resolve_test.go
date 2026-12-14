package remotefs

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func resolveCall(t *testing.T, root, name string) (path, kind, code string) {
	t.Helper()
	payload, err := json.Marshal(map[string]any{"method": "fs.resolve", "root": root, "path": name})
	if err != nil {
		t.Fatal(err)
	}
	data, code := executeForTest(payload)
	if code != "" {
		return "", "", code
	}
	var result struct{ Path, Kind string }
	if err := json.Unmarshal(data, &result); err != nil {
		t.Fatal(err)
	}
	return result.Path, result.Kind, ""
}

// t.TempDir is under /var on macOS, itself a link, so compare against real paths.
func realTempDir(t *testing.T) string {
	t.Helper()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	return dir
}

func TestResolveFollowsLinksWhereverTheyLead(t *testing.T) {
	root, outside := realTempDir(t), realTempDir(t)
	for _, file := range []string{root + "/target", outside + "/secret"} {
		if err := os.WriteFile(file, []byte("x"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	for name, target := range map[string]string{
		root + "/inside":   "target",
		root + "/escape":   outside + "/secret",
		root + "/chain":    "inside",
		root + "/dir-link": outside,
		root + "/dangling": "missing",
		root + "/loop":     "loop",
	} {
		if err := os.Symlink(target, name); err != nil {
			t.Fatal(err)
		}
	}
	for _, tc := range []struct{ name, path, resolved, kind, code string }{
		{"contained", root + "/inside", root + "/target", "file", ""},
		{"escaping", root + "/escape", outside + "/secret", "file", ""},
		{"chain", root + "/chain", root + "/target", "file", ""},
		{"symlinked parent", root + "/dir-link/secret", outside + "/secret", "file", ""},
		{"directory", root + "/dir-link", outside, "directory", ""},
		{"regular file", root + "/target", root + "/target", "file", ""},
		{"dangling", root + "/dangling", "", "", "not_found"},
		{"loop", root + "/loop", "", "", "invalid_path"},
		{"missing", root + "/nothing", "", "", "not_found"},
	} {
		path, kind, code := resolveCall(t, root, tc.path)
		if path != tc.resolved || kind != tc.kind || code != tc.code {
			t.Errorf("%s: got %q %q %q", tc.name, path, kind, code)
		}
	}
}

func TestResolveIgnoresTheRootButStatAndReadStillRefuseLinks(t *testing.T) {
	root, outside := realTempDir(t), realTempDir(t)
	if err := os.WriteFile(outside+"/secret", []byte("x"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside+"/secret", root+"/escape"); err != nil {
		t.Fatal(err)
	}
	// A path outside the root resolves: `root` only names the session.
	if path, _, code := resolveCall(t, root, outside+"/secret"); path != outside+"/secret" || code != "" {
		t.Fatalf("%q %q", path, code)
	}
	// Resolving never opens the door for the other methods.
	if _, code := call(t, root, outside+"/secret", "fs.stat", 0, 1); code != "invalid_path" {
		t.Fatal(code)
	}
	if _, code := call(t, root, root+"/escape", "fs.read", 0, 1); code != "invalid_path" {
		t.Fatal(code)
	}
	if data, code := call(t, root, root+"/escape", "fs.stat", 0, 1); code != "" || !strings.Contains(string(data), `"kind":"symlink"`) {
		t.Fatalf("%s %s", data, code)
	}
}

func TestResolveRejectsMalformedRequests(t *testing.T) {
	for _, payload := range []string{
		`{"method":"fs.resolve","root":"/","path":"relative"}`,
		`{"method":"fs.resolve","root":"/","path":"/a/../b"}`,
		`{"method":"fs.resolve","root":"/","path":"/x","offset":0}`,
		`{"method":"fs.resolve","root":"/","path":"/x","query":"q"}`,
	} {
		if data, code := executeForTest([]byte(payload)); code != "invalid_path" || data != nil {
			t.Errorf("%s: %s %s", payload, data, code)
		}
	}
}
