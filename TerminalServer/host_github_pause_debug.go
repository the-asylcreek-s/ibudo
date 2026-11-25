//go:build ibudo_debug

package main

import (
	"context"
	"os"
)

func pauseAfterGitHubClose(ctx context.Context) {
	if os.Getenv("IBUDO_DEBUG_PAUSE_AFTER_GITHUB_CLOSE") == "1" {
		<-ctx.Done()
	}
}
