package sshclient

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestCatalogValidationAllocationsStayBounded(t *testing.T) {
	root, catalog := testCatalog(t)
	artifact := &catalog.Artifacts[0]
	data := bytes.Repeat([]byte("x"), 8<<20)
	artifact.Size = int64(len(data))
	sum := sha256.Sum256(data)
	artifact.SHA256 = hex.EncodeToString(sum[:])
	if err := os.WriteFile(filepath.Join(root, artifact.Path), data, 0755); err != nil {
		t.Fatal(err)
	}
	manifest, err := json.Marshal(catalog)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "helper-manifest.json"), manifest, 0600); err != nil {
		t.Fatal(err)
	}

	// Validation must not allocate a binary-sized buffer for every catalog.
	runtime.GC()
	var before, after runtime.MemStats
	runtime.ReadMemStats(&before)
	loaded, err := LoadCatalog(root)
	if err != nil {
		t.Fatal(err)
	}
	runtime.ReadMemStats(&after)
	runtime.KeepAlive(loaded)
	if allocated := after.TotalAlloc - before.TotalAlloc; allocated > 1<<20 {
		t.Fatalf("validating an 8 MiB helper allocated %.1f MiB", float64(allocated)/(1<<20))
	}
}

func TestBootstrapReadsArtifactOnlyWhenUploadIsNeeded(t *testing.T) {
	t.Parallel()
	for _, compatible := range []bool{true, false} {
		name := "upload"
		if compatible {
			name = "reuse"
		}
		t.Run(name, func(t *testing.T) {
			root, catalog := testCatalog(t)
			artifact := &catalog.Artifacts[0]
			if err := os.Remove(filepath.Join(root, artifact.Path)); err != nil {
				t.Fatal(err)
			}
			selfCheck := ""
			if compatible {
				selfCheck = string(artifact.SelfCheck()) + "\n"
			}
			platform := map[string]string{"linux": "Linux", "darwin": "Darwin"}[runtime.GOOS]
			calls := 0
			run := func(context.Context, string, []byte) ([]byte, error) {
				calls++
				return []byte(platform + "\x00" + runtime.GOARCH + "\x00/home/test\x00" + selfCheck + "\x001\x00"), nil
			}
			_, err := Install(context.Background(), catalog, run)
			if compatible && err != nil {
				t.Fatal("compatible helper should not need local binary contents", err)
			}
			if !compatible && err == nil {
				t.Fatal("upload accepted a missing local binary")
			}
			if calls != 1 {
				t.Fatalf("expected only a probe, got %d commands", calls)
			}
		})
	}
}

func TestArtifactReadRejectsChangesAfterCatalogValidation(t *testing.T) {
	t.Parallel()
	root, catalog := testCatalog(t)
	artifact := &catalog.Artifacts[0]
	data, err := artifact.readBytes()
	if err != nil {
		t.Fatal(err)
	}
	data[0] ^= 1
	if err := os.WriteFile(filepath.Join(root, artifact.Path), data, 0755); err != nil {
		t.Fatal(err)
	}
	if _, err := artifact.readBytes(); err == nil {
		t.Fatal("accepted changed helper bytes")
	}
}
