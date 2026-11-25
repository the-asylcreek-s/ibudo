package main

import (
	"context"
	"strings"
)

func (w *githubMutationWorker) finishMerge(ctx context.Context, number int) {
	cleanup := w.record.Intent.Cleanup
	if cleanup != (githubMutationCleanup{}) {
		if w.record.Phase < githubMutationCleanupPending && !w.checkpoint(ctx, githubMutationCleanupPending, "") {
			return
		}
		if cleanup.SwitchTarget.FullRef != "" && w.record.CleanupCompleted&githubMutationSwitchedBranch == 0 {
			if !w.switchBranch(ctx) || !w.advance(ctx, githubMutationCleanupPending, w.record.CleanupCompleted|githubMutationSwitchedBranch) {
				return
			}
		}
		if cleanup.LocalHead.FullRef != "" && w.record.CleanupCompleted&githubMutationDeletedLocal == 0 {
			if !w.deleteLocalBranch(ctx) || !w.advance(ctx, githubMutationCleanupPending, w.record.CleanupCompleted|githubMutationDeletedLocal) {
				return
			}
		}
		if cleanup.DeleteRemoteHead && w.record.CleanupCompleted&githubMutationDeletedRemote == 0 {
			if !w.deleteRemoteBranch(ctx) || !w.advance(ctx, githubMutationCleanupPending, w.record.CleanupCompleted|githubMutationDeletedRemote) {
				return
			}
		}
	}
	w.finish(ctx, githubMutationResult{Outcome: "applied", PullRequestNumber: number})
}

func (w *githubMutationWorker) switchBranch(ctx context.Context) bool {
	c := w.checkout
	binding := &w.record.Intent.Cleanup
	target := binding.SwitchTarget
	oid, worktree, ok := githubReadRef(ctx, c, target.FullRef)
	if !ok || worktree != "" && worktree != w.record.CheckoutRoot {
		return false
	}
	current, ok := c.ReadGit(ctx, false, "symbolic-ref", "-q", "HEAD")
	if !ok {
		return false
	}
	dirty, ok := c.ReadGit(ctx, false, "status", "--porcelain=v1", "--untracked-files=no")
	if !ok || dirty != "" {
		return false
	}
	remote := c.Remote(binding.SwitchRemote)
	if remote.Host != w.record.Host || remote.NameWithOwner != binding.SwitchRemoteRepository || !c.FetchRemoteMatches(ctx, binding.SwitchRemote) {
		return false
	}
	live, code := c.Branch(ctx, remote.NameWithOwner, binding.SwitchRemoteRef)
	if code != "" || !githubJournalObjectID(live.OID) ||
		binding.SwitchRemoteObjectID != "" && !strings.EqualFold(live.OID, binding.SwitchRemoteObjectID) {
		return false
	}
	if binding.SwitchRemoteObjectID != "" && current == target.FullRef && strings.EqualFold(oid, live.OID) {
		return true
	}
	if !strings.EqualFold(oid, target.ObjectID) {
		return false
	}
	if current != target.FullRef || binding.SwitchOriginalHead == (githubMutationRef{}) {
		currentOID, _, ok := githubReadRef(ctx, c, current)
		if !ok || !githubJournalObjectID(currentOID) {
			return false
		}
		original := githubMutationRef{FullRef: current, ObjectID: currentOID}
		if binding.SwitchOriginalHead != (githubMutationRef{}) && binding.SwitchOriginalHead != original {
			return false
		}
		binding.SwitchOriginalHead = original
	}
	binding.SwitchRemoteObjectID = live.OID
	if !w.checkpoint(ctx, githubMutationCleanupPending, "fetch_switch_target") {
		return false
	}
	_, fetched := c.Git(ctx, "fetch", "--no-tags", "--no-recurse-submodules", "--", binding.SwitchRemote, binding.SwitchRemoteRef)
	if !gitHubGitSucceeded(fetched) {
		return false
	}
	fetchedOID, ok := c.ReadGit(ctx, false, "rev-parse", "--verify", "FETCH_HEAD")
	if !ok || !strings.EqualFold(fetchedOID, live.OID) {
		return false
	}
	behind, ok := c.ReadGit(ctx, false, "rev-list", "--count", target.ObjectID, "^"+live.OID, "--")
	if !ok || behind != "0" {
		return false
	}
	freshOID, freshWorktree, ok := githubReadRef(ctx, c, target.FullRef)
	freshHead, headOK := c.ReadGit(ctx, false, "symbolic-ref", "-q", "HEAD")
	if !ok || !headOK || freshHead != current || freshOID != oid || freshWorktree != worktree {
		return false
	}
	if current != target.FullRef {
		if !w.checkpoint(ctx, githubMutationCleanupPending, "switch_branch") {
			return false
		}
		_, switched := c.Git(ctx, "switch", "--no-guess", "--", shortGitHubRef(target.FullRef))
		if !gitHubGitSucceeded(switched) {
			return false
		}
	}
	if !strings.EqualFold(oid, live.OID) {
		if !w.checkpoint(ctx, githubMutationCleanupPending, "fast_forward") {
			return false
		}
		_, merged := c.Git(ctx, "merge", "--ff-only", "--", live.OID)
		if !gitHubGitSucceeded(merged) {
			return false
		}
	}
	oid, worktree, ok = githubReadRef(ctx, c, target.FullRef)
	return ok && strings.EqualFold(oid, live.OID) && worktree == w.record.CheckoutRoot
}

func (w *githubMutationWorker) deleteLocalBranch(ctx context.Context) bool {
	c := w.checkout
	target := w.record.Intent.Cleanup.LocalHead
	oid, worktree, ok := githubReadRef(ctx, c, target.FullRef)
	if !ok || worktree != "" {
		return false
	}
	if oid == "" {
		return true
	}
	if !strings.EqualFold(oid, target.ObjectID) || !w.checkpoint(ctx, githubMutationCleanupPending, "delete_local_head") {
		return false
	}
	_, result := c.Git(ctx, "update-ref", "-d", target.FullRef, target.ObjectID)
	return gitHubGitSucceeded(result)
}

func (w *githubMutationWorker) deleteRemoteBranch(ctx context.Context) bool {
	i := w.record.Intent
	// Never delete the PR's own base or a repository's default branch.
	if i.HeadRepository == w.record.Repository && i.Head.FullRef == i.BaseRef {
		return false
	}
	head, code := w.checkout.Branch(ctx, i.HeadRepository, i.Head.FullRef)
	if code != "" {
		return false
	}
	if head.OID == "" {
		return true
	}
	if !strings.EqualFold(head.OID, i.Head.ObjectID) || (head.DefaultRef == "" || head.DefaultRef == i.Head.FullRef) ||
		!w.checkpoint(ctx, githubMutationCleanupPending, "delete_remote_head") {
		return false
	}
	return w.checkout.DeleteRemoteBranch(ctx, i.HeadRepository, i.Head.FullRef)
}
