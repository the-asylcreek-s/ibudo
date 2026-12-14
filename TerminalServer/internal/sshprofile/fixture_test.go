package sshprofile

import (
	"os"
	"path/filepath"
	"testing"
)

// fixturePath resolves a frozen Swift-native fixture. Missing files fail the test.
func fixturePath(t testing.TB, name string) string {
	t.Helper()
	path, err := filepath.Abs(filepath.Join("..", "..", "testdata", "swift-native", name))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(path); err != nil {
		t.Fatalf("frozen fixture missing: %v", err)
	}
	return path
}
