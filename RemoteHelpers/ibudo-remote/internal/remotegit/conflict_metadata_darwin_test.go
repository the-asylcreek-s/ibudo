package remotegit

import (
	"os/exec"
	"path/filepath"
	"testing"
)

func TestConflictRejectsDarwinACL(t *testing.T) {
	s, b := conflictFixture(t)
	if output, err := exec.Command("chmod", "+a", "everyone deny delete", filepath.Join(b.Root, "file")).CombinedOutput(); err != nil {
		t.Fatalf("set ACL: %v %s", err, output)
	}
	result, _, _ := conflictCall(t, s, b, "git.conflictRead", nil)
	if result.Code != "conflict_unsupported" {
		t.Fatal(result)
	}
}
