package main

import (
	"context"
	"crypto/sha256"
	"errors"
	"reflect"
	"strings"
	"testing"

	"ibudo-terminal-server/internal/storage"
)

func githubCloseRequest(id, root string) githubMutationRequest {
	return githubMutationRequest{
		OperationID: id, CheckoutRoot: root, Host: "GitHub.COM", Repository: "Owner/Repo",
		Kind: "close", Intent: githubMutationIntent{Version: 1, PullRequestNumber: 17},
		RequestDigest: sha256.Sum256([]byte("close PR 17")),
	}
}

func TestGitHubJournalDeduplicatesAdmission(t *testing.T) {
	s, _ := storageFixture(t)
	ctx := context.Background()
	request := githubCloseRequest("close-17", "/checkout")
	first, admitted, err := beginGitHubMutation(ctx, s, request)
	if err != nil || !admitted || first.Revision != 1 || first.Phase != githubMutationAdmitted {
		t.Fatalf("begin = %+v, admitted %v, %v", first, admitted, err)
	}
	request.Host, request.Repository = "github.com", "owner/repo"
	retry, admitted, err := beginGitHubMutation(ctx, s, request)
	if err != nil || admitted || retry.OperationID != first.OperationID || retry.Revision != first.Revision || retry.CreatedAt != first.CreatedAt {
		t.Fatalf("retry = %+v, admitted %v, %v", retry, admitted, err)
	}
	for _, intent := range []githubMutationIntent{
		{Version: 1, PullRequestNumber: 18},
		{}, // A receipt lookup can run before the checkout facts are resolved.
	} {
		retryRequest := request
		retryRequest.Intent = intent
		retry, admitted, err := beginGitHubMutation(ctx, s, retryRequest)
		if err != nil || admitted || !reflect.DeepEqual(retry, first) {
			t.Fatalf("retry with different intent = %+v, admitted %v, %v", retry, admitted, err)
		}
	}
	changed := request
	changed.RequestDigest = sha256.Sum256([]byte("other request fields"))
	if _, _, err := beginGitHubMutation(ctx, s, changed); !errors.Is(err, errGitHubMutationIDConflict) {
		t.Fatalf("changed request digest = %v", err)
	}
}

func TestGitHubJournalAdmitsOneOperationAcrossCheckouts(t *testing.T) {
	s, _ := storageFixture(t)
	ctx := context.Background()
	ready := make(chan struct{})
	results := make(chan error, 2)
	for _, request := range []githubMutationRequest{
		githubCloseRequest("first", "/one"),
		githubCloseRequest("second", "/two"),
	} {
		go func() {
			<-ready
			_, _, err := beginGitHubMutation(ctx, s, request)
			results <- err
		}()
	}
	close(ready)
	var admitted, blocked int
	for range 2 {
		err := <-results
		switch {
		case err == nil:
			admitted++
		case errors.Is(err, errGitHubMutationRepoBusy):
			blocked++
		default:
			t.Errorf("admission failed: %v", err)
		}
	}
	if admitted != 1 || blocked != 1 {
		t.Fatalf("admitted %d, blocked %d", admitted, blocked)
	}
}

func TestGitHubJournalReceiptsSurviveReopenAndReleaseRepository(t *testing.T) {
	s, path := storageFixture(t)
	ctx := context.Background()
	request := githubCloseRequest("close-17", "/one")
	first, _, err := beginGitHubMutation(ctx, s, request)
	if err != nil {
		t.Fatal(err)
	}
	progress, err := advanceGitHubMutation(ctx, s, first.OperationID, first.Revision, githubMutationDispatch, 0)
	if err != nil || progress.Phase != githubMutationDispatch || progress.Revision != first.Revision+1 {
		t.Fatalf("advance = %+v, %v", progress, err)
	}
	if _, err := advanceGitHubMutation(ctx, s, first.OperationID, first.Revision, githubMutationConfirmed, 0); !errors.Is(err, errGitHubMutationProgressConflict) {
		t.Fatalf("stale advance = %v", err)
	}
	if _, err := advanceGitHubMutation(ctx, s, first.OperationID, progress.Revision, githubMutationPublishConfirmed, 0); !errors.Is(err, errGitHubMutationProgressConflict) {
		t.Fatalf("backwards advance = %v", err)
	}
	outcome := githubMutationResult{Outcome: "applied", PullRequestNumber: 17}
	if _, err := finishGitHubMutation(ctx, s, first.OperationID, first.Revision, outcome); !errors.Is(err, errGitHubMutationProgressConflict) {
		t.Fatalf("stale finish = %v", err)
	}
	s = storage.Open(path)
	unfinished, err := unfinishedGitHubMutations(ctx, s, "GITHUB.com", "OWNER/repo")
	if err != nil || len(unfinished) != 1 || unfinished[0].OperationID != first.OperationID ||
		unfinished[0].Revision != progress.Revision || unfinished[0].Phase != githubMutationDispatch ||
		unfinished[0].Intent == nil || *unfinished[0].Intent != request.Intent {
		t.Fatalf("unfinished after reopen = %+v, %v", unfinished, err)
	}
	final, err := finishGitHubMutation(ctx, s, first.OperationID, progress.Revision, outcome)
	if err != nil || final.Revision != progress.Revision+1 || final.FinishedAt == "" ||
		final.Phase != githubMutationFinished || final.Intent != nil || final.Result == nil || !reflect.DeepEqual(*final.Result, outcome) {
		t.Fatalf("finish = %+v, %v", final, err)
	}
	s = storage.Open(path)
	receipt, err := gitHubMutationReceipt(ctx, s, first.OperationID)
	if err != nil || !reflect.DeepEqual(receipt, final) {
		t.Fatalf("receipt after reopen = %+v, %v", receipt, err)
	}
	unfinished, err = unfinishedGitHubMutations(ctx, s, request.Host, request.Repository)
	if err != nil || len(unfinished) != 0 {
		t.Fatalf("unfinished after completion = %+v, %v", unfinished, err)
	}
	if _, admitted, err := beginGitHubMutation(ctx, s, githubCloseRequest("next", "/two")); err != nil || !admitted {
		t.Fatalf("begin after release = admitted %v, %v", admitted, err)
	}
	request.Intent = githubMutationIntent{}
	retry, admitted, err := beginGitHubMutation(ctx, s, request)
	if err != nil || admitted || !reflect.DeepEqual(retry, final) {
		t.Fatalf("terminal retry = %+v, admitted %v, %v", retry, admitted, err)
	}
}

func TestGitHubJournalCleanupEvidenceOnlyAccumulates(t *testing.T) {
	s, _ := storageFixture(t)
	ctx := context.Background()
	request := githubCloseRequest("merge-17", "/checkout")
	request.Kind = "merge"
	request.Intent.HeadRepository = "ForkOwner/Repo"
	request.Intent.Head = githubMutationRef{"refs/heads/feature", strings.Repeat("a", 40)}
	request.Intent.MergeMode = "immediate"
	request.RequestDigest = sha256.Sum256([]byte("merge PR 17, expected head " + request.Intent.Head.ObjectID))
	request.Intent.Cleanup = githubMutationCleanup{
		DeleteRemoteHead: true, LocalHead: request.Intent.Head,
	}
	record, _, err := beginGitHubMutation(ctx, s, request)
	if err != nil {
		t.Fatal(err)
	}
	record, err = advanceGitHubMutation(ctx, s, record.OperationID, record.Revision, githubMutationCleanupPending, githubMutationDeletedLocal)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := advanceGitHubMutation(ctx, s, record.OperationID, record.Revision, githubMutationCleanupPending, githubMutationDeletedRemote); !errors.Is(err, errGitHubMutationProgressConflict) {
		t.Fatalf("replaced cleanup evidence = %v", err)
	}
	completed := githubMutationDeletedLocal | githubMutationDeletedRemote
	record, err = advanceGitHubMutation(ctx, s, record.OperationID, record.Revision, githubMutationCleanupPending, completed)
	if err != nil || record.CleanupCompleted != completed {
		t.Fatalf("cleanup progress = %+v, %v", record, err)
	}
}

func TestGitHubJournalKeepsConfirmedPublishAfterPRDispatch(t *testing.T) {
	s, path := storageFixture(t)
	ctx := context.Background()
	request := githubCloseRequest("create", "/checkout")
	request.Kind = "create"
	request.RequestDigest = sha256.Sum256([]byte("title and body"))
	request.Intent.PullRequestNumber = 0
	request.Intent.BaseRef = "refs/heads/main"
	request.Intent.HeadRepository = "Fork/Repo"
	request.Intent.Head = githubMutationRef{FullRef: "refs/heads/feature", ObjectID: strings.Repeat("a", 40)}
	record, _, err := beginGitHubMutation(ctx, s, request)
	if err != nil {
		t.Fatal(err)
	}
	for _, phase := range []githubMutationPhase{
		githubMutationPublishDispatch, githubMutationPublishConfirmed, githubMutationDispatch,
	} {
		record, err = advanceGitHubMutation(ctx, s, record.OperationID, record.Revision, phase, 0)
		if err != nil {
			t.Fatal(err)
		}
	}
	record, err = gitHubMutationReceipt(ctx, storage.Open(path), request.OperationID)
	if err != nil || !record.Published || record.Phase != githubMutationDispatch {
		t.Fatalf("receipt after reopen = %+v, %v", record, err)
	}
}

func TestGitHubJournalListsAllUnfinishedAcrossRepositories(t *testing.T) {
	s, path := storageFixture(t)
	ctx := context.Background()
	for _, id := range []string{"first", "second", "finished"} {
		request := githubCloseRequest(id, "/"+id)
		request.Repository = "Owner/" + id
		record, admitted, err := beginGitHubMutation(ctx, s, request)
		if err != nil || !admitted {
			t.Fatalf("begin %s = admitted %v, %v", id, admitted, err)
		}
		if id == "finished" {
			if _, err := finishGitHubMutation(ctx, s, id, record.Revision, githubMutationResult{Outcome: "not_applied"}); err != nil {
				t.Fatal(err)
			}
		}
	}
	rows, err := allUnfinishedGitHubMutations(ctx, storage.Open(path))
	if err != nil || len(rows) != 2 {
		t.Fatalf("unfinished = %+v, %v", rows, err)
	}
	ids := map[string]bool{}
	for _, row := range rows {
		ids[row.OperationID] = true
	}
	if !ids["first"] || !ids["second"] {
		t.Fatalf("unfinished IDs = %v", ids)
	}
}
