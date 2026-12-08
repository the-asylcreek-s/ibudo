package github

import (
	"context"
	"math"
	"strings"
	"time"

	"ibudo-remote/gitrepository"
)

func (s *Service) RecoverAtStartup() {
	if s.Mutator() == nil || s.storage.StartupFailure() != nil {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	records, err := allUnfinishedGitHubMutations(ctx, s.storage)
	if err != nil {
		return
	}
	for _, record := range records {
		s.scheduleGitHubRecovery(record, nil, "")
	}
}

func (s *Service) scheduleGitHubRecovery(record githubMutationRecord, requestingCheckout *gitrepository.GitHubMutationCheckout, requestingRoot string) {
	if record.Result != nil {
		return
	}
	id := record.OperationID
	if _, loaded := s.runners.LoadOrStore(id, struct{}{}); loaded {
		return
	}
	go s.runGitHubWorker(id, func(ctx context.Context) {
		// The current receipt can have changed before this runner acquired the slot.
		current, err := Receipt(ctx, s.storage, id)
		if err != nil || current.Result != nil || current.Intent == nil {
			return
		}
		w := githubMutationWorker{service: s, record: current, checkout: requestingCheckout, recovering: true,
			alternateCheckout: requestingCheckout != nil && requestingRoot != current.CheckoutRoot}
		if current.Phase == Admitted || current.Phase == githubMutationPublishConfirmed ||
			current.Phase == MetadataDispatch && current.Intent.CreatedPullRequestNumber > 0 {
			w.reconcile(ctx)
			return
		}
		if !w.alternateCheckout {
			release, ok := s.git.AcquireWorkflowLease(current.CheckoutRoot)
			if !ok {
				return
			}
			defer release()
		}
		if w.checkout == nil {
			w.checkout = s.openOriginalGitHubCheckout(ctx, current)
		}
		if w.checkout != nil {
			w.reconcile(ctx)
		}
	})
}

func (s *Service) openOriginalGitHubCheckout(ctx context.Context, record githubMutationRecord) *gitrepository.GitHubMutationCheckout {
	result := s.git.Executor.Execute(ctx, gitrepository.Request{Method: "git.discover", CWD: record.CheckoutRoot},
		nil, func(gitrepository.Event) error { return nil })
	for _, binding := range result.Repositories {
		if binding.Root != record.CheckoutRoot {
			continue
		}
		checkout, code := s.Mutator().OpenGitHubMutationCheckout(ctx, binding.Token, binding.Root)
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
	case Admitted, githubMutationPublishConfirmed:
		w.refuse(ctx, "interrupted_before_dispatch")
		return
	case PublishDispatch:
		// A matching live ref proves the publish consequence. A negative
		// observation alone cannot distinguish a pending or lost write.
		head, code := w.checkout.Branch(ctx, i.HeadRepository, i.Head.FullRef)
		if code == "" && strings.EqualFold(head.OID, i.Head.ObjectID) && w.advance(ctx, githubMutationPublishConfirmed, 0) {
			w.refuse(ctx, "interrupted_before_dispatch")
		}
		return
	case MetadataDispatch:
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
