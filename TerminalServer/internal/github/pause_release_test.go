//go:build !ibudo_debug

package github

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestGitHubAcceptancePause(t *testing.T) {
	blocker := filepath.Join(t.TempDir(), "pause-close")
	if err := os.WriteFile(blocker, nil, 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("IBUDO_DEBUG_PAUSE_AFTER_GITHUB_CLOSE", blocker)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	returned := make(chan struct{})
	go func() {
		pauseAfterGitHubClose(ctx)
		close(returned)
	}()
	select {
	case <-returned:
	case <-time.After(time.Second):
		t.Fatal("release server honored the acceptance pause")
	}
}
