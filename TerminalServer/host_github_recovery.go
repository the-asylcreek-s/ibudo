package main

import (
	"context"
	"math"
	"strings"
	"time"

	"ibudo-remote/gitrepository"
)

func (h *hostServices) recoverGitHubMutationsAtStartup() {
	if h.githubMutator() == nil || h.storage.StartupFailure() != nil {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	records, err := allUnfinishedGitHubMutations(ctx, h.storage)
	if err != nil {
		return
	}
	for _, record := range records {
		h.scheduleGitHubRecovery(record, nil, "")
	}
}

func (h *hostServices) scheduleGitHubRecovery(record githubMutationRecord, requestingCheckout *gitrepository.GitHubMutationCheckout, requestingRoot string) {
	if record.Result != nil {
		return
	}
	id := record.OperationID
	if _, loaded := h.githubRunners.LoadOrStore(id, struct{}{}); loaded {
		return
	}
	go h.runGitHubWorker(id, func(ctx context.Context) {
		// The current receipt can have changed before this runner acquired the slot.
		current, err := gitHubMutationReceipt(ctx, h.storage, id)
		if err != nil || current.Result != nil || current.Intent == nil {
			return
		}
		w := githubMutationWorker{host: h, record: current, checkout: requestingCheckout, recovering: true,
			alternateCheckout: requestingCheckout != nil && requestingRoot != current.CheckoutRoot}
		if current.Phase == githubMutationAdmitted || current.Phase == githubMutationPublishConfirmed ||
			current.Phase == githubMutationMetadataDispatch && current.Intent.CreatedPullRequestNumber > 0 {
			w.reconcile(ctx)
			return
		}
		if !w.alternateCheckout {
			release, ok := h.git.acquireGitHubWorkflowLease(current.CheckoutRoot)
			if !ok {
				return
			}
			defer release()
		}
		if w.checkout == nil {
			w.checkout = h.openOriginalGitHubCheckout(ctx, current)
		}
		if w.checkout != nil {
			w.reconcile(ctx)
		}
	})
}

func (h *hostServices) openOriginalGitHubCheckout(ctx context.Context, record githubMutationRecord) *gitrepository.GitHubMutationCheckout {
	result := h.git.service.Execute(ctx, gitrepository.Request{Method: "git.discover", CWD: record.CheckoutRoot},
		nil, func(gitrepository.Event) error { return nil })
	for _, binding := range result.Repositories {
		if binding.Root != record.CheckoutRoot {
			continue
		}
		checkout, code := h.githubMutator().OpenGitHubMutationCheckout(ctx, binding.Token, binding.Root)
		if code == "" && checkout.Base.Host == record.Host && checkout.Base.NameWithOwner == record.Repository {
			return checkout
		}
		break
	}
	return nil
}

func (w *githubMutationWorker) reconcile(ctx context.Context) {
	i := w.record.Intent
	switch w.record.Phase {
	case githubMutationAdmitted, githubMutationPublishConfirmed:
		w.refuse(ctx, "interrupted_before_dispatch")
		return
	case githubMutationPublishDispatch:
		// A matching live ref proves the publish consequence. A negative
		// observation alone cannot distinguish a pending or lost write.
		head, code := w.checkout.Branch(ctx, i.HeadRepository, i.Head.FullRef)
		if code == "" && strings.EqualFold(head.OID, i.Head.ObjectID) && w.advance(ctx, githubMutationPublishConfirmed, 0) {
			w.refuse(ctx, "interrupted_before_dispatch")
		}
		return
	case githubMutationMetadataDispatch:
		if i.CreatedPullRequestNumber > 0 {
			w.finish(ctx, githubMutationResult{Outcome: "applied", PullRequestNumber: i.CreatedPullRequestNumber, MetadataIncomplete: true})
			return
		}
	}
	if w.record.Kind == "create" {
		number, _, code := w.checkout.FindCreation(ctx, shortGitHubRef(i.BaseRef), i.HeadRepository,
			shortGitHubRef(i.Head.FullRef), i.Head.ObjectID)
		if code == "" && number > i.PreviousPullRequestNumber && number <= math.MaxInt32 {
			w.finish(ctx, githubMutationResult{Outcome: "applied", PullRequestNumber: number, MetadataIncomplete: i.MetadataRequested})
		}
		return
	}
	pr, code := w.checkout.PullRequest(ctx, i.PullRequestNumber)
	if code != "" {
		return
	}
	if w.record.Kind == "close" {
		if pr.State == "CLOSED" {
			w.finish(ctx, githubMutationResult{Outcome: "applied", PullRequestNumber: pr.Number})
		}
		return
	}
	if !matchesGitHubHead(pr, *i) || i.BaseRef != "" && "refs/heads/"+pr.BaseRefName != i.BaseRef {
		return
	}
	if pr.State == "MERGED" {
		w.finishMerge(ctx, pr.Number)
		return
	}
	if pr.State != "OPEN" || i.MergeMode != "deferred" {
		return
	}
	authority, code := w.checkout.MergeAuthority(ctx, pr.Number, pr.BaseRefName, i.MergeMethod)
	if code != "" || authority.MergeQueue == nil || !strings.EqualFold(authority.MergeQueue.Configuration.MergeMethod, i.MergeMethod) {
		return
	}
	if githubMutationAlreadyQueued(authority, i.MergeMethod) {
		w.finish(ctx, githubMutationResult{Outcome: "queued", PullRequestNumber: pr.Number})
	}
}

func githubMutationAlreadyQueued(authority gitrepository.GitHubMutationMergeAuthority, method string) bool {
	entry, auto := authority.MergeQueueEntry, authority.AutoMergeRequest
	if auto != nil && !strings.EqualFold(auto.MergeMethod, method) {
		return false
	}
	if entry == nil {
		return auto != nil
	}
	switch entry.State {
	case "AWAITING_CHECKS", "AWAITINGCHECKS", "QUEUED", "MERGEABLE", "LOCKED", "UNMERGEABLE":
		return entry.ID != ""
	}
	return false
}
