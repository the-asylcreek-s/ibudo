package github

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"

	"ibudo-remote/gitrepository"
)

var errGitHubCleanupCheckpoint = errors.New("could not checkpoint GitHub cleanup")

type CleanupIssue struct {
	Step    string `json:"step"`
	Status  string `json:"status"`
	Code    string `json:"code"`
	Message string `json:"message"`
}

func (issue *CleanupIssue) Error() string { return issue.Message }

func failedGitHubCleanup(code, message string) *CleanupIssue {
	return &CleanupIssue{Status: "failed", Code: code, Message: message}
}

func (w *githubMutationWorker) finishMerge(ctx context.Context, number int) {
	if ctx.Err() != nil {
		return
	}
	cleanup := w.record.Intent.Cleanup
	result := githubMutationResult{Outcome: "applied", PullRequestNumber: number}
	switchPending := cleanup.SwitchTarget.FullRef != "" && w.record.CleanupCompleted&SwitchedBranch == 0
	localDeletePending := cleanup.LocalHead.FullRef != "" && w.record.CleanupCompleted&DeletedLocal == 0
	remoteDeletePending := cleanup.DeleteRemoteHead && w.record.CleanupCompleted&DeletedRemote == 0
	if !switchPending && !localDeletePending && !remoteDeletePending {
		w.finish(ctx, result)
		return
	}
	if _, err := os.Lstat(filepath.Join(w.record.CheckoutRoot, ".git")); errors.Is(err, os.ErrNotExist) {
		result.CleanupIncomplete = true
		result.Message = "Cleanup could not finish because the original checkout is gone."
		w.finish(ctx, result)
		return
	}
	if w.record.Phase < CleanupPending && !w.checkpoint(ctx, CleanupPending, "") {
		return
	}
	local := w.checkout
	if w.alternateCheckout && (switchPending || localDeletePending) {
		local = nil
		if release, ok := w.service.git.AcquireWorkflowLease(w.record.CheckoutRoot); ok {
			defer release()
			local = w.service.openOriginalGitHubCheckout(ctx, w.record)
		}
	}
	localUnavailable := func() error {
		return failedGitHubCleanup("github_cleanup_checkout_unavailable", "The original checkout is unavailable for cleanup.")
	}
	steps := []struct {
		bit     githubMutationCleanupSteps
		name    string
		pending bool
		run     func() error
	}{
		{SwitchedBranch, "switch_branch", switchPending, func() error {
			if local == nil {
				return localUnavailable()
			}
			return w.switchBranch(ctx, local)
		}},
		{DeletedLocal, "delete_local_head", localDeletePending, func() error {
			if cleanup.SwitchTarget.FullRef != "" && w.record.CleanupCompleted&SwitchedBranch == 0 {
				return &CleanupIssue{Status: "skipped", Code: "github_cleanup_local_delete_skipped",
					Message: "Local deletion was skipped because the branch was not switched and updated."}
			}
			if local == nil {
				return localUnavailable()
			}
			return w.deleteLocalBranch(ctx, local)
		}},
		{DeletedRemote, "delete_remote_head", remoteDeletePending, func() error {
			return w.deleteRemoteBranch(ctx)
		}},
	}
	for _, step := range steps {
		if !step.pending {
			continue
		}
		if ctx.Err() != nil {
			return
		}
		err := step.run()
		if ctx.Err() != nil {
			return
		}
		if err != nil {
			issue, ok := err.(*CleanupIssue)
			if !ok {
				return // Leave the journal pending if the effect could not be checkpointed.
			}
			issue.Step = step.name
			result.CleanupIssues = append(result.CleanupIssues, *issue)
			continue
		}
		if !w.advance(ctx, CleanupPending, w.record.CleanupCompleted|step.bit) {
			return
		}
	}
	if len(result.CleanupIssues) > 0 {
		result.CleanupIncomplete = true
		result.Message = "The pull request was merged, but some cleanup could not be completed."
	}
	if ctx.Err() == nil {
		w.finish(ctx, result)
	}
}

func (w *githubMutationWorker) switchBranch(ctx context.Context, c *gitrepository.GitHubMutationCheckout) error {
	binding := &w.record.Intent.Cleanup
	target := binding.SwitchTarget
	guardFailed := failedGitHubCleanup("github_cleanup_switch_target_changed", "The selected switch target or worktree changed before cleanup.")
	effectFailed := failedGitHubCleanup("github_cleanup_switch_failed", "The branch switch and fast-forward could not be confirmed.")
	unreadable := failedGitHubCleanup("github_cleanup_switch_unreadable", "The branch was not switched because the repository could not be read.")
	oid, worktree, ok := githubReadRef(ctx, c, target.FullRef)
	if !ok {
		return unreadable
	}
	if worktree != "" && worktree != w.record.CheckoutRoot {
		return guardFailed
	}
	current, ok := c.ReadGit(ctx, false, "symbolic-ref", "-q", "HEAD")
	if !ok {
		return guardFailed
	}
	dirty, ok := c.ReadGit(ctx, false, "status", "--porcelain=v1", "--untracked-files=no")
	if !ok {
		return unreadable
	}
	if dirty != "" {
		return failedGitHubCleanup("github_cleanup_worktree_dirty", "The branch could not be switched because the worktree has uncommitted changes.")
	}
	address := c.RemoteAddress(binding.SwitchRemote)
	if address.Host != w.record.Host || address.NameWithOwner != binding.SwitchRemoteRepository || !c.FetchRemoteMatches(ctx, binding.SwitchRemote) {
		return guardFailed
	}
	live, code := c.Branch(ctx, c.Remote(binding.SwitchRemote).NameWithOwner, binding.SwitchRemoteRef)
	if code != "" {
		return failedGitHubCleanup("github_cleanup_switch_unreadable", "The branch was not switched because GitHub could not be read.")
	}
	if !githubJournalObjectID(live.OID) ||
		binding.SwitchRemoteObjectID != "" && !strings.EqualFold(live.OID, binding.SwitchRemoteObjectID) {
		return guardFailed
	}
	if binding.SwitchRemoteObjectID != "" && current == target.FullRef && strings.EqualFold(oid, live.OID) {
		return nil
	}
	if !strings.EqualFold(oid, target.ObjectID) {
		return guardFailed
	}
	if current != target.FullRef || binding.SwitchOriginalHead == (Ref{}) {
		currentOID, _, ok := githubReadRef(ctx, c, current)
		if !ok || !githubJournalObjectID(currentOID) {
			return guardFailed
		}
		original := Ref{FullRef: current, ObjectID: currentOID}
		if binding.SwitchOriginalHead != (Ref{}) && binding.SwitchOriginalHead != original {
			return guardFailed
		}
		binding.SwitchOriginalHead = original
	}
	binding.SwitchRemoteObjectID = live.OID
	if !w.checkpoint(ctx, CleanupPending, "fetch_switch_target") {
		return errGitHubCleanupCheckpoint
	}
	_, fetched := c.Git(ctx, "fetch", "--no-tags", "--no-recurse-submodules", "--", binding.SwitchRemote, binding.SwitchRemoteRef)
	if !gitHubGitSucceeded(fetched) {
		return failedGitHubCleanup("github_cleanup_switch_fetch_failed", "The branch was not switched because it could not be fetched.")
	}
	fetchedOID, ok := c.ReadGit(ctx, false, "rev-parse", "--verify", "FETCH_HEAD")
	if !ok || !strings.EqualFold(fetchedOID, live.OID) {
		return guardFailed
	}
	behind, ok := c.ReadGit(ctx, false, "rev-list", "--count", target.ObjectID, "^"+live.OID, "--")
	if !ok || behind != "0" {
		return guardFailed
	}
	freshOID, freshWorktree, ok := githubReadRef(ctx, c, target.FullRef)
	freshHead, headOK := c.ReadGit(ctx, false, "symbolic-ref", "-q", "HEAD")
	if !ok || !headOK || freshHead != current || freshOID != oid || freshWorktree != worktree {
		return guardFailed
	}
	if current != target.FullRef {
		if !w.checkpoint(ctx, CleanupPending, "switch_branch") {
			return errGitHubCleanupCheckpoint
		}
		_, switched := c.Git(ctx, "switch", "--no-guess", "--", shortGitHubRef(target.FullRef))
		if !gitHubGitSucceeded(switched) {
			return effectFailed
		}
	}
	if !strings.EqualFold(oid, live.OID) {
		if !w.checkpoint(ctx, CleanupPending, "fast_forward") {
			return errGitHubCleanupCheckpoint
		}
		_, merged := c.Git(ctx, "merge", "--ff-only", "--", live.OID)
		if !gitHubGitSucceeded(merged) {
			return failedGitHubCleanup("github_cleanup_fast_forward_failed", "The target branch is checked out, but it could not be brought up to date.")
		}
	}
	oid, worktree, ok = githubReadRef(ctx, c, target.FullRef)
	if !ok || !strings.EqualFold(oid, live.OID) || worktree != w.record.CheckoutRoot {
		return effectFailed
	}
	return nil
}

func (w *githubMutationWorker) deleteLocalBranch(ctx context.Context, c *gitrepository.GitHubMutationCheckout) error {
	intent := w.record.Intent
	target := intent.Cleanup.LocalHead
	guardFailed := failedGitHubCleanup("github_cleanup_local_head_changed", "The local branch changed before deletion or is checked out.")
	if target.FullRef != intent.Head.FullRef || !strings.EqualFold(target.ObjectID, intent.Head.ObjectID) {
		return guardFailed
	}
	oid, worktree, ok := githubReadRef(ctx, c, target.FullRef)
	if !ok {
		return failedGitHubCleanup("github_cleanup_local_head_unreadable", "The local branch was not deleted because the repository could not be read.")
	}
	if worktree != "" {
		return guardFailed
	}
	if oid == "" {
		return nil
	}
	if !strings.EqualFold(oid, target.ObjectID) {
		return guardFailed
	}
	if !w.checkpoint(ctx, CleanupPending, "delete_local_head") {
		return errGitHubCleanupCheckpoint
	}
	_, result := c.Git(ctx, "update-ref", "-d", target.FullRef, target.ObjectID)
	if !gitHubGitSucceeded(result) {
		return failedGitHubCleanup("github_cleanup_local_delete_failed", "Local branch deletion was not confirmed. Refresh before retrying.")
	}
	return nil
}

func (w *githubMutationWorker) deleteRemoteBranch(ctx context.Context) error {
	i := w.record.Intent
	protected := failedGitHubCleanup("github_cleanup_remote_head_protected", "The remote branch was not deleted because it is a base or default branch.")
	// Never delete the PR's own base or a repository's default branch.
	if i.HeadRepository == w.record.Repository && i.Head.FullRef == i.BaseRef {
		return protected
	}
	headChanged := CleanupIssue{Status: "skipped", Code: "github_cleanup_remote_head_changed",
		Message: "The remote branch changed before deletion."}
	if w.recovering {
		head, code := w.checkout.Branch(ctx, i.HeadRepository, i.Head.FullRef)
		if code != "" {
			return failedGitHubCleanup("github_cleanup_remote_delete_failed", "Remote branch deletion was not confirmed. Refresh before retrying.")
		}
		if head.OID == "" {
			return nil
		}
		if !strings.EqualFold(head.OID, i.Head.ObjectID) {
			return &headChanged
		}
	}
	// The snapshot's default branch is seconds old on the normal path; recovery
	// can run much later, so it reads the current one.
	repositoryID, defaultRef := i.Cleanup.RemoteHeadRepositoryID, i.Cleanup.RemoteHeadDefaultRef
	if w.recovering || i.HeadRepository != w.record.Repository || repositoryID == "" || defaultRef == "" {
		var code string
		repositoryID, defaultRef, code = w.checkout.RemoteBranchDeletionTarget(ctx, i.HeadRepository)
		if code != "" {
			return failedGitHubCleanup("github_cleanup_remote_head_unreadable", "The remote branch was not deleted because GitHub could not be read.")
		}
	}
	if defaultRef == i.Head.FullRef {
		return protected
	}
	if !w.checkpoint(ctx, CleanupPending, "delete_remote_head") {
		return errGitHubCleanupCheckpoint
	}
	if w.checkout.DeleteRemoteBranch(ctx, repositoryID, i.Head.FullRef, i.Head.ObjectID) {
		return nil
	}
	// GitHub does not document a distinct response code for an OID mismatch.
	// Read the ref after an unconfirmed update to distinguish a changed or absent tip.
	head, code := w.checkout.Branch(ctx, i.HeadRepository, i.Head.FullRef)
	if code == "" {
		if head.OID == "" {
			return nil
		}
		if !strings.EqualFold(head.OID, i.Head.ObjectID) {
			return &headChanged
		}
	}
	return failedGitHubCleanup("github_cleanup_remote_delete_failed", "Remote branch deletion was not confirmed. Refresh before retrying.")
}
