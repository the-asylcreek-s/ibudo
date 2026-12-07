package main

import (
	"context"
	"math"
	"strings"
	"time"

	"ibudo-remote/gitrepository"

	"ibudo-terminal-server/internal/hostapi"
)

func prepareGitHubMutation(ctx context.Context, checkout *gitrepository.GitHubMutationCheckout, input githubMutationInput) (githubMutationIntent, string) {
	intent := githubMutationIntent{Version: 1, PullRequestNumber: input.Number}
	switch input.Kind {
	case "create":
		c := input.Create
		remote, code := createRemote(ctx, checkout, c)
		if code != "" {
			return intent, code
		}
		head := checkout.Remote(remote)
		if !strings.EqualFold(head.NameWithOwner, c.HeadRepository) {
			return intent, "stale_context"
		}
		intent.Head, intent.HeadRepository = c.Head, head.NameWithOwner
		intent.BaseRef = c.BaseRef
		intent.MetadataRequested = len(c.Metadata.Assignees)+len(c.Metadata.Labels)+len(c.Metadata.Reviewers) != 0
		if !checkout.CreateInputFits(shortGitHubRef(c.BaseRef), shortGitHubRef(c.Head.FullRef), head.NameWithOwner, c.Title, c.Body, c.Draft) {
			return intent, "invalid_request"
		}
	case "merge":
		m := input.Merge
		pr, code := checkout.PullRequest(ctx, input.Number)
		if code != "" {
			return intent, code
		}
		intent.Head, intent.HeadRepository = m.Head, strings.ToLower(m.HeadRepository)
		if !matchesGitHubHead(pr, intent) || "refs/heads/"+pr.BaseRefName != m.BaseRef || pr.State != "OPEN" || pr.IsDraft {
			return intent, "stale_context"
		}
		intent.BaseRef = m.BaseRef
		intent.MergeMode, intent.MergeMethod = m.Mode, m.Method
		intent.Cleanup = m.cleanup()
		c := &intent.Cleanup
		if c.SwitchTarget.FullRef != "" && c.SwitchRemote == "" {
			c.SwitchRemote, c.SwitchRemoteRef, code = githubUpstream(ctx, checkout, c.SwitchTarget.FullRef)
			if code != "" {
				return intent, code
			}
		}
		if c.SwitchRemote != "" {
			remote := checkout.Remote(c.SwitchRemote)
			if remote.Host != checkout.Base.Host || remote.NameWithOwner != checkout.Base.NameWithOwner {
				return intent, "stale_context"
			}
			c.SwitchRemoteRepository = remote.NameWithOwner
		}
	}
	if !intent.normalize(checkout.Base.Host, input.Kind) {
		return intent, "invalid_request"
	}
	return intent, ""
}

func matchesGitHubHead(pr gitrepository.GitHubMutationPR, intent githubMutationIntent) bool {
	return "refs/heads/"+pr.HeadRefName == intent.Head.FullRef &&
		strings.EqualFold(pr.HeadRefOid, intent.Head.ObjectID) &&
		strings.EqualFold(pr.HeadRepository.NameWithOwner, intent.HeadRepository)
}

func (h *hostServices) runGitHubWorker(id string, run func(context.Context)) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()
	defer h.invalidate(hostapi.DomainGitHub)
	defer h.githubRunners.Delete(id)
	run(ctx)
}

type githubMutationWorker struct {
	host              *hostServices
	checkout          *gitrepository.GitHubMutationCheckout
	record            githubMutationRecord
	recovering        bool
	alternateCheckout bool
}

func (w *githubMutationWorker) checkpoint(ctx context.Context, phase githubMutationPhase, step string) bool {
	w.record.Intent.DispatchStep = step
	next, err := checkpointGitHubMutation(ctx, w.host.storage, w.record, phase)
	if err != nil {
		return false
	}
	w.record = next
	w.host.invalidate(hostapi.DomainGitHub)
	return true
}

func (w *githubMutationWorker) advance(ctx context.Context, phase githubMutationPhase, completed githubMutationCleanupSteps) bool {
	next, err := advanceGitHubMutation(ctx, w.host.storage, w.record.OperationID, w.record.Revision, phase, completed)
	if err != nil {
		return false
	}
	w.record = next
	w.host.invalidate(hostapi.DomainGitHub)
	return true
}

func (w *githubMutationWorker) finish(ctx context.Context, result githubMutationResult) {
	if result.MetadataIncomplete {
		result.Message = "The pull request was created, but some metadata could not be applied."
	} else if w.record.Published && result.Outcome == "not_applied" {
		result.Message = "The branch was pushed, but the pull request was not created."
	}
	// Once the result is known, a spent worker deadline must not strand it.
	persistCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
	defer cancel()
	if _, err := finishGitHubMutation(persistCtx, w.host.storage, w.record.OperationID, w.record.Revision, result); err == nil {
		w.host.invalidate(hostapi.DomainGitHub)
	}
}

func (w *githubMutationWorker) refuse(ctx context.Context, code string) {
	w.finish(ctx, githubMutationResult{Outcome: "not_applied", Failure: code})
}

func (h *hostServices) applyGitHubMutation(ctx context.Context, checkout *gitrepository.GitHubMutationCheckout, record githubMutationRecord, input githubMutationInput) {
	w := githubMutationWorker{host: h, checkout: checkout, record: record}
	switch input.Kind {
	case "create":
		w.create(ctx, *input.Create)
	case "close", "merge":
		w.mutatePullRequest(ctx, input.Close)
	}
}

func (w *githubMutationWorker) mutatePullRequest(ctx context.Context, close *githubCloseInput) {
	i := w.record.Intent
	var pr gitrepository.GitHubMutationPR
	var snapshot gitrepository.GitHubMutationMergeSnapshot
	var code string
	if w.record.Kind == "merge" {
		snapshot, code = w.checkout.MergeSnapshot(ctx, i.PullRequestNumber, shortGitHubRef(i.BaseRef))
		pr = snapshot.MutationPR
	} else {
		pr, code = w.checkout.PullRequest(ctx, i.PullRequestNumber)
	}
	if code != "" {
		w.refuse(ctx, code)
		return
	}
	if pr.State != "OPEN" {
		w.refuse(ctx, "stale_context")
		return
	}
	if w.record.Kind == "close" && ("refs/heads/"+pr.BaseRefName != close.BaseRef ||
		!matchesGitHubHead(pr, githubMutationIntent{Head: close.Head, HeadRepository: close.HeadRepository})) {
		w.refuse(ctx, "stale_context")
		return
	}
	if w.record.Kind == "merge" {
		if !matchesGitHubHead(pr, *i) || pr.IsDraft || "refs/heads/"+pr.BaseRefName != i.BaseRef {
			w.refuse(ctx, "stale_context")
			return
		}
		authority, code := snapshot.MergeAuthority(i.MergeMethod)
		if code != "" {
			w.refuse(ctx, code)
			return
		}
		allowed := false
		if i.MergeMode == "deferred" {
			matchingQueue := authority.MergeQueue != nil && strings.EqualFold(authority.MergeQueue.Configuration.MergeMethod, i.MergeMethod)
			if matchingQueue && githubMutationAlreadyQueued(authority, i.MergeMethod) {
				w.finish(ctx, githubMutationResult{Outcome: "queued", PullRequestNumber: pr.Number})
				return
			}
			allowed = matchingQueue && authority.MergeQueueEntry == nil && authority.AutoMergeRequest == nil &&
				authority.ViewerCanEnableAutoMerge != nil && *authority.ViewerCanEnableAutoMerge
		} else {
			allowed = authority.MergeQueue == nil && authority.AutoMergeRequest == nil && authority.MergeQueueEntry == nil &&
				pr.Mergeable == "MERGEABLE" && pr.MergeStateStatus == "CLEAN" &&
				snapshot.OrdinaryMergeAllowed(i.MergeMethod)
		}
		if !allowed {
			w.refuse(ctx, "merge_not_authorized")
			return
		}
		if i.Cleanup.DeleteRemoteHead && i.HeadRepository == w.record.Repository {
			id, defaultRef, code := snapshot.RemoteBranchDeletionTarget(w.record.Repository)
			if code == "" && githubJournalBranch(defaultRef) {
				i.Cleanup.RemoteHeadRepositoryID = id
				i.Cleanup.RemoteHeadDefaultRef = defaultRef
			}
		}
	}
	if !w.checkpoint(ctx, githubMutationDispatch, w.record.Kind) {
		return
	}
	if w.record.Kind == "close" {
		ok, refusal := w.checkout.Close(ctx, pr.Number)
		switch {
		case refusal != "":
			w.refuse(ctx, refusal)
		case !ok:
			w.reconcile(ctx)
		default:
			w.completeGitHubClose(ctx, pr.Number)
		}
		return
	}
	confirmation, refusal := w.checkout.Merge(ctx, pr.ID, pr.HeadRefOid, i.MergeMethod, i.MergeMode == "deferred")
	if refusal != "" {
		w.refuse(ctx, refusal)
		return
	}
	if confirmation.ID == "" || i.MergeMode == "deferred" {
		w.reconcile(ctx)
		return
	}
	if !w.checkpoint(ctx, githubMutationConfirmed, "") {
		return
	}
	if confirmation.State == "MERGED" && confirmation.Merged && matchesGitHubHead(confirmation, *i) &&
		"refs/heads/"+confirmation.BaseRefName == i.BaseRef {
		w.finishMerge(ctx, pr.Number)
		return
	}
	w.reconcile(ctx)
}

func (w *githubMutationWorker) completeGitHubClose(ctx context.Context, number int) {
	pauseAfterGitHubClose(ctx)
	w.finish(ctx, githubMutationResult{Outcome: "applied", PullRequestNumber: number})
}

func shortGitHubRef(full string) string {
	return strings.TrimPrefix(full, "refs/heads/")
}

// The selected remote is only a choice among the checkout's configured remotes.
// An existing upstream pins both the remote and the remote-side ref.
func createRemote(ctx context.Context, checkout *gitrepository.GitHubMutationCheckout, input *githubCreateInput) (string, string) {
	if input.SourceRef != "" {
		if checkout.Remote(input.HeadRemote).Host != checkout.Base.Host {
			return "", "repositoryUnresolved"
		}
		return input.HeadRemote, ""
	}
	name, ref, code := githubUpstream(ctx, checkout, input.LocalRef)
	if code != "" {
		return "", code
	}
	if name == "" {
		name = input.HeadRemote
		if input.Head.FullRef != input.LocalRef {
			return "", "stale_context"
		}
	} else if ref != input.Head.FullRef || input.HeadRemote != "" && input.HeadRemote != name {
		return "", "stale_context"
	}
	if !githubMutationRemoteName(name) || checkout.Remote(name).Host != checkout.Base.Host {
		return "", "repositoryUnresolved"
	}
	return name, ""
}

func githubUpstream(ctx context.Context, checkout *gitrepository.GitHubMutationCheckout, fullRef string) (string, string, string) {
	text, ok := checkout.ReadGit(ctx, false, "for-each-ref", "--format=%(refname)%00%(upstream:remotename)%00%(upstream:remoteref)", "--", fullRef)
	prefix := fullRef + "\x00"
	if !ok || strings.Contains(text, "\n") || !strings.HasPrefix(text, prefix) {
		return "", "", "stale_context"
	}
	remote, ref, _ := strings.Cut(strings.TrimPrefix(text, prefix), "\x00")
	if remote != "" && (!githubMutationRemoteName(remote) || !githubJournalBranch(ref)) {
		return "", "", "stale_context"
	}
	return remote, ref, ""
}

func githubReadRef(ctx context.Context, checkout *gitrepository.GitHubMutationCheckout, fullRef string) (oid, worktree string, ok bool) {
	text, ok := checkout.ReadGit(ctx, false, "for-each-ref", "--format=%(refname)%00%(objectname)%00%(worktreepath)", "--", fullRef)
	if !ok || strings.Contains(text, "\n") {
		return "", "", false
	}
	if !strings.HasPrefix(text, fullRef+"\x00") {
		return "", "", true
	}
	oid, worktree, ok = strings.Cut(strings.TrimPrefix(text, fullRef+"\x00"), "\x00")
	return oid, worktree, ok && githubJournalObjectID(oid)
}

func (w *githubMutationWorker) create(ctx context.Context, input githubCreateInput) {
	i := w.record.Intent
	c := w.checkout
	base, code := c.Branch(ctx, w.record.Repository, i.BaseRef)
	if code != "" {
		w.refuse(ctx, code)
		return
	}
	if !githubJournalObjectID(base.OID) {
		w.refuse(ctx, "stale_context")
		return
	}
	remote, code := createRemote(ctx, c, &input)
	if code != "" || c.Remote(remote).NameWithOwner != i.HeadRepository {
		w.refuse(ctx, "stale_context")
		return
	}
	head, code := c.Branch(ctx, i.HeadRepository, i.Head.FullRef)
	if code != "" {
		w.refuse(ctx, code)
		return
	}
	plan := "push"
	if strings.EqualFold(head.OID, i.Head.ObjectID) {
		plan = "none"
	} else if head.OID == "" {
		plan = "publish"
	}
	if input.Publish.Plan != plan || !strings.EqualFold(*input.Publish.ExpectedRemoteHead, head.OID) {
		w.refuse(ctx, "stale_context")
		return
	}
	if head.OwnerKind != "User" && (head.OwnerKind != "Organization" || i.HeadRepository != w.record.Repository) {
		w.refuse(ctx, "unsupported_head_owner")
		return
	}
	number, open, code := c.FindCreation(ctx, shortGitHubRef(i.BaseRef), i.HeadRepository, shortGitHubRef(i.Head.FullRef), i.Head.ObjectID)
	if code != "" {
		w.refuse(ctx, code)
		return
	}
	if open {
		w.refuse(ctx, "existing_pull_request")
		return
	}
	i.PreviousPullRequestNumber = number
	if !w.createLocalMatches(ctx, input) {
		w.refuse(ctx, "stale_context")
		return
	}
	tracking, _, ok := githubReadRef(ctx, c, input.trackingRef(remote))
	if !ok || tracking != "" && !strings.EqualFold(tracking, head.OID) {
		w.refuse(ctx, "stale_context")
		return
	}
	tracked := tracking != ""
	if input.SourceRef == "" {
		upstream, _, code := githubUpstream(ctx, c, input.LocalRef)
		if code != "" || upstream != "" && !tracked {
			w.refuse(ctx, "stale_context")
			return
		}
		tracked = upstream != ""
	}
	if input.SourceRef == input.trackingRef(remote) && !strings.EqualFold(head.OID, i.Head.ObjectID) {
		w.refuse(ctx, "stale_context")
		return
	}
	if plan != "none" {
		if !tracked && head.OID != "" || !c.PushRemoteMatches(ctx, remote) {
			w.refuse(ctx, "stale_context")
			return
		}
		if head.OID != "" {
			if !githubJournalObjectID(head.OID) {
				w.refuse(ctx, "stale_context")
				return
			}
			count, ok := c.ReadGit(ctx, false, "rev-list", "--count", head.OID, "^"+i.Head.ObjectID, "--")
			if !ok || count != "0" {
				w.refuse(ctx, "behind_upstream")
				return
			}
		}
		if !w.checkpoint(ctx, githubMutationPublishDispatch, "publish") {
			return
		}
		output, result := c.Git(ctx, "push", "--porcelain", "--no-follow-tags", "--recurse-submodules=no", "--force-with-lease="+i.Head.FullRef+":"+head.OID, "--",
			remote, i.Head.ObjectID+":"+i.Head.FullRef)
		if !gitHubGitSucceeded(result) {
			if !result.DidStart || githubPushRejected(output, i.Head.FullRef) {
				w.refuse(ctx, "push_failed")
			} else {
				w.reconcile(ctx)
			}
			return
		}
		if !w.advance(ctx, githubMutationPublishConfirmed, 0) {
			return
		}
		head, code = c.Branch(ctx, i.HeadRepository, i.Head.FullRef)
		if code != "" || !strings.EqualFold(head.OID, i.Head.ObjectID) || !w.createLocalMatches(ctx, input) {
			w.refuse(ctx, "stale_context")
			return
		}
		_, open, code = c.FindCreation(ctx, shortGitHubRef(i.BaseRef), i.HeadRepository, shortGitHubRef(i.Head.FullRef), i.Head.ObjectID)
		if code != "" || open {
			w.refuse(ctx, "create_preflight_failed")
			return
		}
	}
	if !w.checkpoint(ctx, githubMutationDispatch, "create") {
		return
	}
	number, refusal := c.Create(ctx, shortGitHubRef(i.BaseRef), shortGitHubRef(i.Head.FullRef),
		i.HeadRepository, input.Title, input.Body, input.Draft)
	if refusal != "" {
		w.refuse(ctx, refusal)
		return
	}
	if number <= 0 || number > math.MaxInt32 {
		w.reconcile(ctx)
		return
	}
	w.record.Intent.CreatedPullRequestNumber = number
	metadata := input.Metadata
	result := githubMutationResult{Outcome: "applied", PullRequestNumber: number}
	if len(metadata.Assignees)+len(metadata.Labels)+len(metadata.Reviewers) != 0 {
		if !w.checkpoint(ctx, githubMutationMetadataDispatch, "metadata") {
			return
		}
		result.MetadataIncomplete = !c.ApplyMetadata(ctx, number, metadata.Assignees, metadata.Labels, metadata.Reviewers,
			func(step string) bool { return w.checkpoint(ctx, githubMutationMetadataDispatch, step) })
	}
	w.finish(ctx, result)
}

func (w *githubMutationWorker) createLocalMatches(ctx context.Context, input githubCreateInput) bool {
	ref := input.SourceRef
	if ref == "" {
		current, ok := w.checkout.ReadGit(ctx, false, "symbolic-ref", "-q", "HEAD")
		if !ok || current != input.LocalRef {
			return false
		}
		ref = current
	}
	oid, _, ok := githubReadRef(ctx, w.checkout, ref)
	return ok && strings.EqualFold(oid, input.Head.ObjectID)
}

func gitHubGitSucceeded(result gitrepository.Result) bool {
	return result.DidStart && result.ExitCode == 0 && result.Code == "" && !result.Cancelled && !result.TimedOut && !result.StdoutTruncated
}

// Porcelain reports a definitive rejection per ref on stdout. Other failures
// can happen after the remote has accepted the ref and need read reconciliation.
func githubPushRejected(output, expectedRef string) bool {
	for line := range strings.SplitSeq(output, "\n") {
		fields := strings.SplitN(line, "\t", 3)
		if len(fields) != 3 || fields[0] != "!" {
			continue
		}
		_, ref, found := strings.Cut(fields[1], ":")
		if found && ref == expectedRef && (strings.HasPrefix(fields[2], "[rejected]") ||
			strings.HasPrefix(fields[2], "[remote rejected]")) {
			return true
		}
	}
	return false
}
