//go:build !ibudo_debug

package main

import (
	"context"
	"testing"
	"time"
)

func TestGitHubAcceptancePause(t *testing.T) {
	t.Setenv("IBUDO_DEBUG_PAUSE_AFTER_GITHUB_CLOSE", "1")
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
