package main

import (
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"

	"ibudo-remote/internal/protocol"
)

func TestHelperFreshnessRejectsChangedSourceWithoutReplacingBundle(t *testing.T) {
	t.Parallel()
	repo := repositoryRoot(t)
	root := t.TempDir()
	files := []string{
		"scripts/build-ibudo-remote.sh",
		"scripts/verify-ibudo-remote-bundle.sh",
		"RemoteHelpers/ibudo-remote/go.mod",
	}
	for _, relative := range files {
		data, err := os.ReadFile(filepath.Join(repo, relative))
		if err != nil {
			t.Fatal(err)
		}
		destination := filepath.Join(root, relative)
		if err := os.MkdirAll(filepath.Dir(destination), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(destination, data, 0755); err != nil {
			t.Fatal(err)
		}
	}
	source := filepath.Join(root, "RemoteHelpers/ibudo-remote/cmd/ibudo-remote/main.go")
	if err := os.MkdirAll(filepath.Dir(source), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(root, "Ibudo"), 0755); err != nil {
		t.Fatal(err)
	}
	writeSource := func(value string) {
		t.Helper()
		if err := os.WriteFile(source, []byte("package main\nfunc main() { println("+value+") }\n"), 0644); err != nil {
			t.Fatal(err)
		}
	}
	writeSource(`"before"`)
	builder := filepath.Join(root, "scripts/build-ibudo-remote.sh")
	if output, err := exec.Command(builder).CombinedOutput(); err != nil {
		t.Fatalf("initial sync: %v: %s", err, output)
	}
	bundle := filepath.Join(root, "Ibudo/remote-helpers")
	original := filepath.Join(root, "original")
	if err := copyTree(bundle, original); err != nil {
		t.Fatal(err)
	}
	if output, err := exec.Command(builder, "--check").CombinedOutput(); err != nil {
		t.Fatalf("fresh check: %v: %s", err, output)
	}
	writeSource(`"after"`)
	output, err := exec.Command(builder, "--check").CombinedOutput()
	if err == nil || !bytes.Contains(output, []byte("just remote-helper-sync")) {
		t.Fatalf("stale check: %v: %s", err, output)
	}
	if output, err := exec.Command("diff", "-rq", original, bundle).CombinedOutput(); err != nil {
		t.Fatalf("check changed shipping bundle: %v: %s", err, output)
	}
	if output, err := exec.Command(builder).CombinedOutput(); err != nil {
		t.Fatalf("changed sync: %v: %s", err, output)
	}
	before, after := manifestAppVersion(t, original), manifestAppVersion(t, bundle)
	if !strings.HasPrefix(before, protocol.HelperVersion+"-") || before == after {
		t.Fatalf("install folder must follow helper bytes: before=%q after=%q", before, after)
	}
	entries, err := os.ReadDir(filepath.Join(root, "Ibudo"))
	if err != nil {
		t.Fatal(err)
	}
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), ".remote-helpers-") {
			t.Fatalf("staging tree left behind: %s", entry.Name())
		}
	}
}

func TestPackagedHelperComparisonRejectsInternallyValidOlderBundle(t *testing.T) {
	t.Parallel()
	repo := repositoryRoot(t)
	root := filepath.Join(t.TempDir(), "remote-helpers")
	if err := copyTree(filepath.Join(repo, "Ibudo/remote-helpers"), root); err != nil {
		t.Fatal(err)
	}
	verifier := filepath.Join(repo, "scripts/verify-ibudo-remote-bundle.sh")
	if output, err := exec.Command(verifier, "--compare-shipping", root).CombinedOutput(); err != nil {
		t.Fatalf("identical bundle: %v: %s", err, output)
	}
	mutate := exec.Command("python3", "-c", `
import hashlib, json, pathlib, sys
root = pathlib.Path(sys.argv[1])
manifest_path = root / 'helper-manifest.json'
manifest = json.loads(manifest_path.read_text())
artifact = manifest['artifacts'][0]
path = root / artifact['path']
data = path.read_bytes() + b'older build fixture'
path.write_bytes(data)
artifact['size'] = len(data)
artifact['sha256'] = hashlib.sha256(data).hexdigest()
build_id = hashlib.sha256(''.join(a['sha256'] + '\n' for a in manifest['artifacts']).encode()).hexdigest()[:12]
manifest['appVersion'] = manifest['appVersion'].rsplit('-', 1)[0] + '-' + build_id
manifest_path.write_text(json.dumps(manifest))
`, root)
	if output, err := mutate.CombinedOutput(); err != nil {
		t.Fatalf("fixture: %v: %s", err, output)
	}
	if output, err := exec.Command(verifier, root).CombinedOutput(); err != nil {
		t.Fatalf("fixture should remain internally valid: %v: %s", err, output)
	}
	if output, err := exec.Command(verifier, "--compare-shipping", root).CombinedOutput(); err == nil {
		t.Fatalf("stale bundle accepted: %s", output)
	}
}

func TestAtomicSwapFailurePreservesOldTreeAndSuccessExchanges(t *testing.T) {
	t.Parallel()
	repo := repositoryRoot(t)
	script := filepath.Join(repo, "scripts", "build-ibudo-remote.sh")
	root := t.TempDir()
	old := filepath.Join(root, "old")
	newTree := filepath.Join(root, "new")
	os.Mkdir(old, 0755)
	os.Mkdir(newTree, 0755)
	os.WriteFile(filepath.Join(old, "value"), []byte("old"), 0644)
	os.WriteFile(filepath.Join(newTree, "value"), []byte("new"), 0644)
	failed := exec.Command(script, "--test-swap", old, newTree)
	failed.Env = append(os.Environ(), "IBUDO_REMOTE_SWAP_FAIL=1")
	if err := failed.Run(); err == nil {
		t.Fatal("injected swap failure succeeded")
	}
	assertFile(t, filepath.Join(old, "value"), "old")
	assertFile(t, filepath.Join(newTree, "value"), "new")
	if output, err := exec.Command(script, "--test-swap", old, newTree).CombinedOutput(); err != nil {
		t.Fatalf("swap: %v: %s", err, output)
	}
	assertFile(t, filepath.Join(old, "value"), "new")
	assertFile(t, filepath.Join(newTree, "value"), "old")
}

func TestVerifierRejectsExtraNodesAndIncorrectModes(t *testing.T) {
	t.Parallel()
	repo := repositoryRoot(t)
	source := filepath.Join(repo, "Ibudo", "remote-helpers")
	verifier := filepath.Join(repo, "scripts", "verify-ibudo-remote-bundle.sh")
	tests := map[string]func(string) error{
		"extra directory": func(root string) error { return os.Mkdir(filepath.Join(root, "extra"), 0755) },
		"fifo":            func(root string) error { return syscall.Mkfifo(filepath.Join(root, "fifo"), 0600) },
		"symlink":         func(root string) error { return os.Symlink("helper-manifest.json", filepath.Join(root, "link")) },
		"binary 0777": func(root string) error {
			return os.Chmod(filepath.Join(root, "bin", "ibudo-remote", "linux-amd64", "ibudo-remote"), 0777)
		},
		"directory 0750": func(root string) error {
			return os.Chmod(filepath.Join(root, "bin", "ibudo-remote", "linux-arm64"), 0750)
		},
	}
	for name, mutate := range tests {
		t.Run(name, func(t *testing.T) {
			root := filepath.Join(t.TempDir(), "remote-helpers")
			if err := copyTree(source, root); err != nil {
				t.Fatal(err)
			}
			if err := mutate(root); err != nil {
				t.Fatal(err)
			}
			if err := exec.Command(verifier, root).Run(); err == nil {
				t.Fatal("invalid tree accepted")
			}
		})
	}
}

func manifestAppVersion(t *testing.T, bundle string) string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(bundle, "helper-manifest.json"))
	if err != nil {
		t.Fatal(err)
	}
	var manifest struct{ AppVersion string }
	if err := json.Unmarshal(data, &manifest); err != nil {
		t.Fatal(err)
	}
	return manifest.AppVersion
}

func repositoryRoot(t *testing.T) string {
	t.Helper()
	root, err := filepath.Abs("../../../..")
	if err != nil {
		t.Fatal(err)
	}
	return root
}

func copyTree(source, destination string) error {
	return filepath.Walk(source, func(path string, info os.FileInfo, walkError error) error {
		if walkError != nil {
			return walkError
		}
		relative, err := filepath.Rel(source, path)
		if err != nil {
			return err
		}
		target := filepath.Join(destination, relative)
		if info.IsDir() {
			return os.MkdirAll(target, info.Mode().Perm())
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		return os.WriteFile(target, data, info.Mode().Perm())
	})
}

func assertFile(t *testing.T, path, expected string) {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil || string(data) != expected {
		t.Fatalf("%s=%q err=%v", path, data, err)
	}
}
