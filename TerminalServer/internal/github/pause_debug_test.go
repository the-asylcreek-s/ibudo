//go:build ibudo_debug

package github

import (
	"context"
	"crypto/sha256"
	"os"
	"path/filepath"
	"testing"
)

func TestGitHubClosePersistsAfterPauseCancellation(t *testing.T) {
	s, path := storageFixture(t)
	blocker := filepath.Join(filepath.Dir(path), "pause-close")
	if err := os.WriteFile(blocker, nil, 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("IBUDO_DEBUG_PAUSE_AFTER_GITHUB_CLOSE", blocker)
	seeded, admitted, err := Begin(context.Background(), s, Request{OperationID: "close", CheckoutRoot: t.TempDir(),
		Host: "github.com", Repository: "fixture/project", Kind: "close", Intent: Intent{Version: 1, PullRequestNumber: 7},
		RequestDigest: sha256.Sum256([]byte("close"))})
	if err != nil || !admitted {
		t.Fatalf("seed: %t %v", admitted, err)
	}
	if _, err = Advance(context.Background(), s, "close", seeded.Revision, Dispatch, 0); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	row, err := Receipt(ctx, s, "close")
	if err != nil {
		t.Fatal(err)
	}
	cancel()
	worker := githubMutationWorker{service: &Service{storage: s, invalidate: func() {}}, record: row}
	worker.completeGitHubClose(ctx, 7)
	row, err = Receipt(context.Background(), s, "close")
	if err != nil || row.Result == nil || row.Result.Outcome != "applied" {
		t.Fatalf("pause cancellation prevented receipt: %+v %v", row.Result, err)
	}
}
