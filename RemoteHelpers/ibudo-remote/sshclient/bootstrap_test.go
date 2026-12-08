package sshclient

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	"ibudo-remote/internal/protocol"
)

func testCatalog(t *testing.T) (string, *Catalog) {
	t.Helper()
	root := t.TempDir()
	script := []byte("#!/bin/sh\nif [ \"$1\" = self-check ]; then printf '%s\\n' \"$EXPECTED_SELF_CHECK\"; else exit 1; fi\n")
	sum := sha256.Sum256(script)
	a := Artifact{Platform: runtime.GOOS + "-" + runtime.GOARCH, Path: "bin/helper", Size: int64(len(script)), SHA256: hex.EncodeToString(sum[:]), Executable: true, Capabilities: []Capability{protocol.Control, protocol.FilesystemTransport, protocol.RemoteToolIngress}}
	if !validPlatform(a.Platform) {
		t.Skip("unsupported helper platform")
	}
	c := &Catalog{Format: 1, AppVersion: "test", HelperVersion: protocol.HelperVersion, ProtocolVersion: 1, Artifacts: []Artifact{a}}
	if err := os.Mkdir(filepath.Join(root, "bin"), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, a.Path), script, 0755); err != nil {
		t.Fatal(err)
	}
	data, _ := json.Marshal(c)
	if err := os.WriteFile(filepath.Join(root, "helper-manifest.json"), data, 0600); err != nil {
		t.Fatal(err)
	}
	loaded, err := LoadCatalog(root)
	if err != nil {
		t.Fatal(err)
	}
	return root, loaded
}

func TestCatalogVerifiesActualArtifactAndRejectsTamper(t *testing.T) {
	t.Parallel()
	root, c := testCatalog(t)
	path := filepath.Join(root, c.Artifacts[0].Path)
	if err := os.WriteFile(path, bytes.Repeat([]byte("x"), int(c.Artifacts[0].Size)), 0755); err != nil {
		t.Fatal(err)
	}
	if _, err := LoadCatalog(root); err == nil {
		t.Fatal("tampered helper accepted")
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("/bin/sh", path); err != nil {
		t.Fatal(err)
	}
	if _, err := LoadCatalog(root); err == nil {
		t.Fatal("symlink helper accepted")
	}
}

func TestBootstrapInstallsVerifiedCandidateAndReusesExactSelfCheck(t *testing.T) {
	t.Parallel()
	_, catalog := testCatalog(t)
	home := t.TempDir()
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	run := func(ctx context.Context, command string, input []byte) ([]byte, error) {
		cmd := exec.CommandContext(ctx, "/bin/sh", "-c", command)
		cmd.Env = append(os.Environ(), "HOME="+home, "EXPECTED_SELF_CHECK="+string(catalog.Artifacts[0].SelfCheck()))
		cmd.Stdin = bytes.NewReader(input)
		return cmd.Output()
	}
	installed, err := Install(ctx, catalog, run)
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(home, ".ibudo/bin/ibudo-remote", catalog.AppVersion, installed.Artifact.Platform, "ibudo-remote")
	info, err := os.Stat(path)
	if err != nil || info.Mode().Perm() != 0755 {
		t.Fatal(info, err)
	}
	if info.Size() != installed.Artifact.Size {
		t.Fatal("wrong installed size")
	}
	before := info.ModTime()
	if _, err := Install(ctx, catalog, run); err != nil {
		t.Fatal(err)
	}
	info, err = os.Stat(path)
	if err != nil || info.ModTime() != before {
		t.Fatal("matching helper replaced", err)
	}
	entries, err := filepath.Glob(filepath.Join(filepath.Dir(path), "ibudo-upload-*"))
	if err != nil || len(entries) != 0 {
		t.Fatal("upload candidate leaked", entries, err)
	}
}

func TestBootstrapRejectsSymlinkedInstallationDirectory(t *testing.T) {
	t.Parallel()
	_, catalog := testCatalog(t)
	home := t.TempDir()
	outside := t.TempDir()
	if err := os.Symlink(outside, filepath.Join(home, ".ibudo")); err != nil {
		t.Fatal(err)
	}
	run := func(ctx context.Context, command string, input []byte) ([]byte, error) {
		cmd := exec.CommandContext(ctx, "/bin/sh", "-c", command)
		cmd.Env = append(os.Environ(), "HOME="+home)
		cmd.Stdin = bytes.NewReader(input)
		return cmd.Output()
	}
	if _, err := Install(context.Background(), catalog, run); err == nil {
		t.Fatal("installed through symlink")
	}
	entries, err := os.ReadDir(outside)
	if err != nil || len(entries) != 0 {
		t.Fatal("changed external target", err)
	}
}
