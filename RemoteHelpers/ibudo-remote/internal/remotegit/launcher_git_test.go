package remotegit

import (
	"context"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestLauncherGitFollowsDeveloperDir(t *testing.T) {
	t.Parallel()
	output, err := exec.Command("/usr/bin/xcode-select", "-p").Output()
	if err != nil {
		t.Skip("no developer directory selected")
	}
	developer := strings.TrimSpace(string(output))
	want := filepath.Join(developer, "usr", "bin", "git")
	if got := launcherGit(context.Background(), []string{"DEVELOPER_DIR=" + developer}); got != want {
		t.Fatalf("DEVELOPER_DIR=%s resolved %q, want %q", developer, got, want)
	}
	if got := launcherGit(context.Background(), []string{"DEVELOPER_DIR=/var/empty"}); got != "/usr/bin/git" {
		t.Fatalf("invalid DEVELOPER_DIR resolved %q, want the launcher", got)
	}
}
