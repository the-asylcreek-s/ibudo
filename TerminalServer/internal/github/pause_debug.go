//go:build ibudo_debug

package github

import (
	"context"
	"os"
	"time"
)

func pauseAfterGitHubClose(ctx context.Context) {
	path := os.Getenv("IBUDO_DEBUG_PAUSE_AFTER_GITHUB_CLOSE")
	if path == "" {
		return
	}
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	for {
		if _, err := os.Stat(path); err != nil {
			return
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}
