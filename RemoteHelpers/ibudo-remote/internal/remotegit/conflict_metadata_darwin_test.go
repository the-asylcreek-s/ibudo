package remotegit

import (
	"os/exec"
	"path/filepath"
	"testing"
)

func TestConflictRejectsDarwinACL(t *testing.T) {
	t.Parallel()
	s, b := conflictFixture(t)
	path := filepath.Join(b.Root, "file")
	if output, err := exec.Command("chmod", "+a", "everyone deny delete", path).CombinedOutput(); err != nil {
		t.Fatalf("set ACL: %v %s", err, output)
	}
	// The ACL blocks the fixture's RemoveAll; cleanups run in reverse, so this clears it first.
	t.Cleanup(func() { _ = exec.Command("chmod", "-N", path).Run() })
	result, _, _ := conflictCall(t, s, b, "git.conflictRead", nil)
	if result.Code != "conflict_unsupported" {
		t.Fatal(result)
	}
}
