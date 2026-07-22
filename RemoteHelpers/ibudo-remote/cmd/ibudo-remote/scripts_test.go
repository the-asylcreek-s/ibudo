package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"testing"
)

func TestAtomicSwapFailurePreservesOldTreeAndSuccessExchanges(t *testing.T) {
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
