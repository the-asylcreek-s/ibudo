package remotegit

import (
	"os"
	"path/filepath"
	"testing"
)

func TestLauncherGitFollowsDeveloperDir(t *testing.T) {
	root := t.TempDir()
	bin := filepath.Join(root, "Xcode.app", "Contents", "Developer", "usr", "bin")
	if err := os.MkdirAll(bin, 0o755); err != nil {
		t.Fatal(err)
	}
	git := filepath.Join(bin, "git")
	if err := os.WriteFile(git, []byte("#!/bin/sh\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	for _, dir := range []string{filepath.Join(root, "Xcode.app"), filepath.Join(root, "Xcode.app", "Contents", "Developer")} {
		if got := launcherGit([]string{"DEVELOPER_DIR=/elsewhere", "DEVELOPER_DIR=" + dir}); got != git {
			t.Fatalf("DEVELOPER_DIR=%s resolved %q, want %q", dir, got, git)
		}
	}
	if got := developerDirGit(root); got != "" {
		t.Fatalf("directory without git resolved %q", got)
	}
}
