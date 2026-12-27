package server

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-terminal-server/internal/github"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
)

func (f *githubWorkflowFixture) fixtureBranch(oid string) string {
	branch := "null"
	if oid != "" {
		branch = fmt.Sprintf(`{"target":{"oid":%q}}`, oid)
	}
	return fmt.Sprintf(`{"data":{"repository":{"nameWithOwner":"fixture/project","owner":{"login":"fixture","__typename":"User"},"defaultBranchRef":{"name":"main"},"ref":%s}}}`, branch)
}

func TestGitHubCreatePublishesAndPreservesPartialResults(t *testing.T) {
	t.Parallel()
	for _, mode := range []string{"accepted", "rejected", "renamed_repository"} {
		t.Run(mode, func(t *testing.T) {
			t.Parallel()
			reject := mode == "rejected"
			f := newGitHubWorkflowFixture(t)
			var creates, issues, reviews atomic.Int32
			formBody := "secret-form-body"
			if reject {
				// Escaping a supported body can exceed the host line bound.
				formBody = strings.Repeat("secret-form-body\n", 4000)
			}
			f.transport = func(r *http.Request) (*http.Response, error) {
				body := fixtureJSON(r)
				switch {
				case r.URL.Path == "/graphql" && strings.Contains(body, "qualifiedName"):
					if strings.Contains(body, "refs/heads/main") {
						return fixtureHTTP(200, f.fixtureBranch(f.baseOID))
					}
					head, _ := exec.Command("git", "--git-dir", f.remoteDir, "rev-parse", "--verify", "refs/heads/topic").Output()
					return fixtureHTTP(200, f.fixtureBranch(strings.TrimSpace(string(head))))
				case r.URL.Path == "/graphql" && strings.Contains(body, "pullRequests"):
					return fixtureHTTP(200, `{"data":{"repository":{"nameWithOwner":"fixture/project","pullRequests":{"nodes":[],"pageInfo":{"hasNextPage":false}}}}}`)
				case r.Method == "POST" && r.URL.Path == "/repos/fixture/project/pulls":
					creates.Add(1)
					expected, _ := json.Marshal(map[string]any{"base": "main", "body": formBody, "draft": true, "head": "topic", "title": "Fixture PR"})
					if body != string(expected) {
						t.Error("create payload differs from typed form")
					}
					if reject {
						return fixtureHTTP(422, `{"message":"Validation Failed","errors":[{"code":"custom","message":"No commits between main and topic"}]}`)
					}
					return fixtureHTTP(201, `{"number":7}`)
				case r.Method == "GET" && r.URL.Path == "/user":
					return fixtureHTTP(200, `{"login":"fixture-owner"}`)
				case r.Method == "PATCH" && r.URL.Path == "/repos/fixture/project/issues/7":
					issues.Add(1)
					if body != `{"assignees":["fixture-owner"],"labels":["ready"]}` {
						t.Errorf("metadata payload: %s", body)
					}
					return fixtureHTTP(200, "{}")
				case r.Method == "POST" && r.URL.Path == "/repos/fixture/project/pulls/7/requested_reviewers":
					reviews.Add(1)
					if body != `{"reviewers":["person"],"team_reviewers":["team"]}` {
						t.Errorf("reviewer payload: %s", body)
					}
					return fixtureHTTP(422, `{"message":"sensitive-upstream-error"}`)
				default:
					t.Errorf("unexpected request: %s %s %s", r.Method, r.URL.Path, body)
					return fixtureHTTP(500, "{}")
				}
			}
			if mode == "renamed_repository" {
				f.renameRepository()
			}
			h, repo := f.host("epoch", false)
			scope := github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "create"}
			input := github.Input{Kind: "create", ExpectedHost: "github.com", ExpectedRepository: "fixture/project",
				Create: &github.CreateInput{Publish: github.CreatePublish{Plan: "publish", ExpectedRemoteHead: new("")}, BaseRef: "refs/heads/main",
					HeadRemote: "origin", HeadRepository: "fixture/project", Head: github.Ref{FullRef: "refs/heads/topic", ObjectID: f.oid}, LocalRef: "refs/heads/topic",
					Title: "Fixture PR", Body: formBody, Draft: true,
					Metadata: github.CreateMetadata{Assignees: []string{"@me"}, Labels: []string{"ready"}, Reviewers: []string{"person", "fixture/team"}}}}
			if reject {
				fixtureBeginViaExchange(t, h, scope, input)
			} else {
				fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "begin", scope, input))
			}
			done := fixtureAwait(t, h, scope, func(s github.Status) bool { return s.Result != nil })
			if !done.Published || creates.Load() != 1 {
				t.Fatalf("publish/create result: %+v %+v, creates=%d", done, done.Result, creates.Load())
			}
			if reject {
				if done.Result.Outcome != "not_applied" || done.Result.Message != "No commits between main and topic" || issues.Load()+reviews.Load() != 0 {
					t.Fatalf("pushed but not created: %+v", done.Result)
				}
			} else if done.Result.Outcome != "applied" || !done.Result.MetadataIncomplete || issues.Load() != 1 || reviews.Load() != 1 {
				t.Fatalf("partial success: %+v, issues=%d reviews=%d", done.Result, issues.Load(), reviews.Load())
			}
			receipt := fixtureMutationRPC(t, h, context.Background(), "complete", scope, github.Input{})
			for _, secret := range []string{"owner-secret", "secret-form-body", "sensitive-upstream-error"} {
				if strings.Contains(string(receipt.Result), secret) {
					t.Fatalf("receipt leaked %s", secret)
				}
				for _, suffix := range []string{"", "-wal"} {
					data, _ := os.ReadFile(h.storage.Path() + suffix)
					if strings.Contains(string(data), secret) {
						t.Fatalf("journal leaked %s", secret)
					}
				}
			}
		})
	}
}

func TestGitHubMergeModesAndCleanupAfterDisconnect(t *testing.T) {
	t.Parallel()
	for _, mode := range []string{"immediate", "missing_merge_confirmation", "mismatched_merge_confirmation", "refused_merge", "deferred", "already_queued", "dirty_worktree", "moved_remote_head", "unconfirmed_remote_delete", "default_remote_head", "already_deleted_remote_head", "resume_matching_remote_head", "resume_moved_remote_head", "resume_remote_head_read_failed", "cleanup_checkpoint_failed", "cleanup_advance_failed", "renamed_repository", "resume_renamed_repository", "switch_to_fork_branch", "switch_to_renamed_fork_branch", "switch_to_renamed_fork_branch_resumed"} {
		t.Run(mode, func(t *testing.T) {
			t.Parallel()
			f := newGitHubWorkflowFixture(t)
			resume := mode == "already_deleted_remote_head" || strings.HasPrefix(mode, "resume_")
			f.git("push", "--", f.remoteDir, "topic:main")
			if mode != "already_deleted_remote_head" {
				f.git("push", "--", f.remoteDir, "topic:topic")
			}
			remoteHead := func() string {
				return f.git("--git-dir", f.remoteDir, "for-each-ref", "--format=%(objectname)", "refs/heads/topic")
			}
			switchRemote, switchBranch := "origin", "main"
			if strings.HasPrefix(mode, "switch_to_") {
				switchRemote, switchBranch = "fork", "mine"
				owner := "contributor"
				if strings.HasPrefix(mode, "switch_to_renamed_fork_branch") {
					owner = "former-contributor"
				}
				f.git("remote", "add", "fork", "https://github.com/"+owner+"/project.git")
				f.git("branch", "mine", f.baseOID)
			}
			var newerOID string
			if mode == "moved_remote_head" || mode == "resume_moved_remote_head" {
				newerOID = f.git("commit-tree", f.oid+"^{tree}", "-p", f.oid, "-m", "pushed during cleanup")
			}
			if mode == "resume_moved_remote_head" {
				f.git("push", "--", f.remoteDir, newerOID+":refs/heads/topic")
			}
			var merged, queued atomic.Bool
			var merges, deletes, readbacks, deletionTargets, remoteHeadReads atomic.Int32
			started, release := make(chan struct{}), make(chan struct{})
			t.Cleanup(func() {
				select {
				case <-release:
				default:
					close(release)
				}
			})
			deferred := mode == "deferred" || mode == "already_queued"
			queued.Store(mode == "already_queued")
			f.transport = func(r *http.Request) (*http.Response, error) {
				body := fixtureJSON(r)
				switch {
				case r.Method == "GET" && r.URL.Path == "/repos/fixture/project/rules/branches/main":
					if deferred {
						return fixtureHTTP(200, `[{"type":"merge_queue","parameters":{"merge_method":"SQUASH"}}]`)
					}
					return fixtureHTTP(200, "[]")
				case r.URL.Path == "/graphql" && strings.Contains(body, "updateRefs("):
					deletes.Add(1)
					if resume && remoteHeadReads.Load() == 0 {
						t.Error("recovery dispatched deletion before reading the remote head")
					}
					var request struct {
						Variables struct {
							Input struct {
								RepositoryID string
								RefUpdates   []struct{ Name, BeforeOid, AfterOid string }
							}
						}
					}
					if err := json.Unmarshal([]byte(body), &request); err != nil {
						t.Error(err)
						return fixtureHTTP(500, "{}")
					}
					input := request.Variables.Input
					if input.RepositoryID != "head-repo-node" || len(input.RefUpdates) != 1 {
						t.Errorf("delete target: %+v", input)
						return fixtureHTTP(500, "{}")
					}
					update := input.RefUpdates[0]
					if update.Name != "refs/heads/topic" || update.BeforeOid != f.oid || update.AfterOid != strings.Repeat("0", 40) {
						t.Errorf("conditional deletion: %+v", update)
						return fixtureHTTP(500, "{}")
					}
					if mode == "unconfirmed_remote_delete" {
						return nil, io.ErrUnexpectedEOF
					}
					// Model the API's atomic compare-and-delete on the fixture remote.
					if _, err := exec.Command("git", "--git-dir", f.remoteDir, "update-ref", "-d", update.Name, update.BeforeOid).CombinedOutput(); err != nil {
						return fixtureHTTP(200, `{"data":{"updateRefs":null},"errors":[{"message":"Ref update rejected"}]}`)
					}
					return fixtureHTTP(200, `{"data":{"updateRefs":{"__typename":"UpdateRefsPayload"}}}`)
				case r.URL.Path == "/graphql" && strings.Contains(body, "mutation("):
					merges.Add(1)
					if mode == "already_queued" {
						t.Error("already queued PR triggered another GitHub mutation")
						return fixtureHTTP(500, "{}")
					}
					operation := "mergePullRequest"
					if deferred {
						operation = "enablePullRequestAutoMerge"
					}
					if !strings.Contains(body, operation) || !strings.Contains(body, f.oid) || !strings.Contains(body, "SQUASH") {
						t.Errorf("merge payload: %s", body)
					}
					close(started)
					<-release
					if mode == "refused_merge" {
						return fixtureHTTP(200, `{"data":{"mergePullRequest":null},"errors":[{"type":"UNPROCESSABLE","path":["mergePullRequest"],"message":"Pull Request is not mergeable"}]}`)
					}
					merged.Store(!deferred)
					queued.Store(deferred)
					if mode == "moved_remote_head" {
						f.git("push", "--", f.remoteDir, newerOID+":refs/heads/topic")
					}
					switch mode {
					case "immediate", "mismatched_merge_confirmation":
						for _, field := range []string{"state", "merged", "headRefName", "headRefOid", "headRepository", "baseRefName"} {
							if !strings.Contains(body, field) {
								t.Errorf("merge mutation omitted %s: %s", field, body)
							}
						}
						oid := f.oid
						if mode == "mismatched_merge_confirmation" {
							oid = f.baseOID
						}
						return fixtureHTTP(200, fmt.Sprintf(`{"data":{"%s":{"pullRequest":{"id":"pr-node","state":"MERGED","merged":true,"headRefName":"topic","headRefOid":%q,"headRepository":{"nameWithOwner":"fixture/project"},"baseRefName":"main"}}}}`, operation, oid))
					}
					return fixtureHTTP(200, fmt.Sprintf(`{"data":{"%s":{"pullRequest":{"id":"pr-node"}}}}`, operation))
				case r.URL.Path == "/graphql" && strings.Contains(body, "viewerCanEnableAutoMerge"):
					queue, request := "null", "null"
					if deferred {
						queue = `{"configuration":{"mergeMethod":"SQUASH"}}`
					}
					if queued.Load() {
						request = `{"mergeMethod":"SQUASH"}`
					}
					if !strings.Contains(body, "statusCheckRollup") { // Deferred reconciliation.
						return fixtureHTTP(200, fmt.Sprintf(`{"data":{"repository":{"nameWithOwner":"fixture/project","pullRequest":{"baseRefName":"main","viewerCanEnableAutoMerge":true,"mergeQueue":%s,"mergeQueueEntry":null,"autoMergeRequest":%s}}}}`, queue, request))
					}
					defaultBranch := "main"
					if mode == "default_remote_head" {
						defaultBranch = "topic"
					}
					if !strings.Contains(body, "defaultBranchRef") {
						t.Error("merge snapshot did not request the default branch")
					}
					pr := strings.TrimSuffix(f.fixturePR("OPEN"), "}}}}")
					pr += fmt.Sprintf(`,"viewerCanEnableAutoMerge":true,"mergeQueue":%s,"mergeQueueEntry":null,"autoMergeRequest":%s,
						"commits":{"nodes":[{"commit":{"oid":%q,"statusCheckRollup":null}}]}},"squashMergeAllowed":true,
						"id":"head-repo-node","owner":{"login":"fixture"},"defaultBranchRef":{"name":%q}}}}`, queue, request, f.oid, defaultBranch)
					return fixtureHTTP(200, pr)
				case r.URL.Path == "/graphql" && strings.Contains(body, "qualifiedName"):
					if strings.Contains(body, "refs/heads/topic") {
						remoteHeadReads.Add(1)
						if mode == "resume_remote_head_read_failed" {
							return fixtureHTTP(200, `{"errors":[{"message":"Remote ref lookup failed"}]}`)
						}
						return fixtureHTTP(200, f.fixtureBranch(remoteHead()))
					}
					if switchRemote == "fork" {
						if !strings.Contains(body, "contributor") {
							t.Errorf("the switch did not read the fork: %s", body)
						}
						return fixtureHTTP(200, strings.ReplaceAll(f.fixtureBranch(f.oid), `"fixture`, `"contributor`))
					}
					return fixtureHTTP(200, f.fixtureBranch(f.oid))
				case r.URL.Path == "/graphql" && strings.Contains(body, "defaultBranchRef"):
					deletionTargets.Add(1)
					return fixtureHTTP(200, `{"data":{"repository":{"nameWithOwner":"fixture/project","id":"head-repo-node","owner":{"login":"fixture"},"defaultBranchRef":{"name":"main"}}}}`)
				case r.URL.Path == "/graphql" && strings.Contains(body, "pullRequest(number"):
					if resume || merged.Load() {
						readbacks.Add(1)
						return fixtureHTTP(200, f.fixturePR("MERGED"))
					}
					return fixtureHTTP(200, f.fixturePR("OPEN"))
				default:
					t.Errorf("unexpected request: %s %s %s", r.Method, r.URL.Path, body)
					return fixtureHTTP(500, "{}")
				}
			}
			if strings.HasSuffix(mode, "renamed_repository") {
				f.renameRepository()
			}
			h, repo := f.host("epoch", false)
			scope := github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "merge"}
			if resume {
				ctx := context.Background()
				f.seed(h, scope.OperationID, "merge", github.Intent{
					Version: 1, PullRequestNumber: 7, BaseRef: "refs/heads/main", MergeMode: "immediate", MergeMethod: "squash",
					Head: github.Ref{FullRef: "refs/heads/topic", ObjectID: f.oid}, HeadRepository: "fixture/project",
					Cleanup: github.Cleanup{DeleteRemoteHead: true}, DispatchStep: "delete_remote_head",
				}, github.CleanupPending)
				fixtureStatus(t, fixtureMutationRPC(t, h, ctx, "recover", scope, github.Input{}))
				done := fixtureAwait(t, h, scope, func(s github.Status) bool { return s.Result != nil })
				wantDeletes := int32(0)
				if mode == "resume_matching_remote_head" || mode == "resume_renamed_repository" {
					wantDeletes = 1
				}
				wantHead := newerOID
				if mode == "resume_remote_head_read_failed" {
					wantHead = f.oid
				}
				if done.Result.Outcome != "applied" || merges.Load() != 0 ||
					remoteHeadReads.Load() != 1 || deletes.Load() != wantDeletes || remoteHead() != wantHead {
					t.Fatalf("resumed deletion: %+v, tip reads=%d, writes=%d, remote head=%q", done.Result, remoteHeadReads.Load(), deletes.Load(), remoteHead())
				}
				switch mode {
				case "resume_moved_remote_head", "resume_remote_head_read_failed":
					want := github.CleanupIssue{Step: "delete_remote_head", Status: "skipped",
						Code: "github_cleanup_remote_head_changed", Message: "The remote branch changed before deletion."}
					if mode == "resume_remote_head_read_failed" {
						want.Status = "failed"
						want.Code = "github_cleanup_remote_delete_failed"
						want.Message = "Remote branch deletion was not confirmed. Refresh before retrying."
					}
					issues := done.Result.CleanupIssues
					if !done.Result.CleanupIncomplete || done.CleanupCompleted != 0 || len(issues) != 1 || issues[0] != want {
						t.Fatalf("remote cleanup receipt: %+v, completed=%d", done.Result, done.CleanupCompleted)
					}
				default:
					if done.Result.CleanupIncomplete || done.CleanupCompleted != github.DeletedRemote {
						t.Fatalf("resumed deletion incomplete: %+v, completed=%d", done.Result, done.CleanupCompleted)
					}
				}
				return
			}
			m := &github.MergeInput{BaseRef: "refs/heads/main", Mode: "deferred", Method: "squash", HeadRepository: "fixture/project", Head: github.Ref{FullRef: "refs/heads/topic", ObjectID: f.oid}}
			if !deferred {
				m.Mode = "immediate"
				m.SwitchTarget = github.Ref{FullRef: "refs/heads/" + switchBranch, ObjectID: f.baseOID}
				m.SwitchRemote, m.SwitchRemoteRef = switchRemote, "refs/heads/main"
				m.DeleteLocalHead, m.DeleteRemoteHead = m.Head, true
			}
			input := github.Input{Kind: "merge", Number: 7, ExpectedHost: "github.com", ExpectedRepository: "fixture/project", Merge: m}
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			fixtureStatus(t, fixtureMutationRPC(t, h, ctx, "begin", scope, input))
			if mode == "already_queued" {
				done := fixtureAwait(t, h, scope, func(s github.Status) bool { return s.Result != nil })
				if done.Result.Outcome != "queued" || merges.Load() != 0 {
					t.Fatalf("already queued result: %+v, merges=%d", done.Result, merges.Load())
				}
				return
			}
			select {
			case <-started:
			case <-time.After(10 * time.Second):
				t.Fatal("merge did not dispatch")
			}
			cancel()
			switch mode {
			case "dirty_worktree":
				if err := os.WriteFile(filepath.Join(repo.Root, "staged.txt"), []byte("uncommitted"), 0600); err != nil {
					t.Fatal(err)
				}
				f.git("add", "--", "staged.txt")
			case "cleanup_checkpoint_failed", "cleanup_advance_failed", "switch_to_renamed_fork_branch_resumed":
				db, err := storage.OpenDatabase(h.storage.Path(), "rw")
				if err != nil {
					t.Fatal(err)
				}
				defer db.Close()
				condition := "json_extract(NEW.intent, '$.dispatchStep') = 'fetch_switch_target'"
				if mode == "cleanup_advance_failed" {
					condition = "NEW.cleanup_completed != OLD.cleanup_completed"
				}
				if _, err := db.Exec("CREATE TRIGGER reject_cleanup BEFORE UPDATE ON github_mutations WHEN " + condition +
					" BEGIN SELECT RAISE(ABORT, 'injected cleanup write failure'); END"); err != nil {
					t.Fatal(err)
				}
			}
			close(release)
			journalFailure := mode == "cleanup_checkpoint_failed" || mode == "cleanup_advance_failed" || mode == "switch_to_renamed_fork_branch_resumed"
			done := fixtureAwait(t, h, scope, func(s github.Status) bool {
				return s.Result != nil || journalFailure && !s.Running && s.Phase == "cleanup_pending"
			})
			if merges.Load() != 1 {
				t.Fatalf("merge dispatches: %d", merges.Load())
			}
			switch mode {
			case "immediate", "missing_merge_confirmation", "mismatched_merge_confirmation", "renamed_repository", "switch_to_fork_branch", "switch_to_renamed_fork_branch":
				wantReadbacks := int32(1)
				if mode == "immediate" {
					wantReadbacks = 0
				}
				if readbacks.Load() != wantReadbacks {
					t.Errorf("post-write reads=%d, want %d", readbacks.Load(), wantReadbacks)
				}
				if done.Result == nil || done.Result.Outcome != "applied" ||
					done.CleanupCompleted != github.AllCleanup || deletes.Load() != 1 ||
					f.git("symbolic-ref", "HEAD") != "refs/heads/"+switchBranch || f.git("rev-parse", "HEAD") != f.oid ||
					f.git("for-each-ref", "refs/heads/topic") != "" || remoteHead() != "" {
					t.Fatalf("cleanup after disconnect: %+v %+v, deletes=%d, remote head=%q", done, done.Result, deletes.Load(), remoteHead())
				}
				if deletionTargets.Load() != 0 || remoteHeadReads.Load() != 0 {
					t.Fatalf("remote reads: metadata=%d tip=%d, want 0, 0", deletionTargets.Load(), remoteHeadReads.Load())
				}
			case "refused_merge":
				pending, err := github.Unfinished(context.Background(), h.storage, "github.com", "fixture/project")
				if done.Result.Outcome != "not_applied" || done.Result.Message != "Pull Request is not mergeable" || deletes.Load() != 0 || err != nil || len(pending) != 0 {
					t.Fatalf("refused merge: %+v, pending=%+v %v", done.Result, pending, err)
				}
			case "deferred":
				if done.Result == nil || done.Result.Outcome != "queued" || deletes.Load() != 0 || done.CleanupCompleted != 0 {
					t.Fatalf("queue receipt: %+v %+v", done, done.Result)
				}
			case "dirty_worktree", "moved_remote_head", "unconfirmed_remote_delete", "default_remote_head":
				if done.Result == nil || done.Result.Outcome != "applied" || !done.Result.CleanupIncomplete {
					t.Fatalf("cleanup failure did not finish the merge: %+v %+v", done, done.Result)
				}
				if mode == "dirty_worktree" {
					if done.CleanupCompleted != github.DeletedRemote || deletes.Load() != 1 || f.git("symbolic-ref", "HEAD") != "refs/heads/topic" {
						t.Fatalf("dirty switch did not preserve the worktree and continue to remote deletion: %+v, deletes=%d", done, deletes.Load())
					}
					issues := done.Result.CleanupIssues
					if len(issues) != 2 || issues[0].Step != "switch_branch" || issues[0].Status != "failed" ||
						issues[0].Code != "github_cleanup_worktree_dirty" || issues[1].Step != "delete_local_head" || issues[1].Status != "skipped" {
						t.Fatalf("missing switch or local deletion diagnostics: %+v", issues)
					}
				} else {
					wantDeletes, wantOID := int32(1), f.oid
					status, code, message := "failed", "github_cleanup_remote_head_changed", "The remote branch changed before deletion."
					switch mode {
					case "moved_remote_head":
						status, wantOID = "skipped", newerOID
					case "default_remote_head":
						wantDeletes = 0
						code, message = "github_cleanup_remote_head_protected", "The remote branch was not deleted because it is a base or default branch."
						if deletionTargets.Load() != 0 {
							t.Fatal("default branch guard did not use the merge snapshot")
						}
					case "unconfirmed_remote_delete":
						code, message = "github_cleanup_remote_delete_failed", "Remote branch deletion was not confirmed. Refresh before retrying."
					}
					if done.CleanupCompleted != github.SwitchedBranch|github.DeletedLocal || deletes.Load() != wantDeletes || remoteHead() != wantOID {
						t.Fatalf("remote cleanup effect or prior progress: %+v, deletes=%d, remote head=%q", done, deletes.Load(), remoteHead())
					}
					issues := done.Result.CleanupIssues
					want := github.CleanupIssue{Step: "delete_remote_head", Status: status, Code: code, Message: message}
					if len(issues) != 1 || issues[0] != want {
						t.Fatalf("remote cleanup diagnostics: %+v", issues)
					}
				}
				pending, err := github.Unfinished(context.Background(), h.storage, "github.com", "fixture/project")
				if err != nil || len(pending) != 0 {
					t.Fatalf("finished merge retained exclusion: %+v %v", pending, err)
				}
			case "cleanup_checkpoint_failed", "cleanup_advance_failed", "switch_to_renamed_fork_branch_resumed":
				if done.Result != nil || done.Phase != "cleanup_pending" || done.CleanupCompleted != 0 || deletes.Load() != 0 {
					t.Fatalf("journal failure did not keep the row pending: %+v %+v, deletes=%d", done, done.Result, deletes.Load())
				}
				db, err := storage.OpenDatabase(h.storage.Path(), "rw")
				if err != nil {
					t.Fatal(err)
				}
				if _, err = db.Exec("DROP TRIGGER reject_cleanup"); err != nil {
					t.Fatal(err)
				}
				db.Close()
				if mode == "switch_to_renamed_fork_branch_resumed" {
					// The same server resumes, and has learned the fork's new name since.
					fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "recover", scope, github.Input{}))
				} else {
					h, repo = f.host("cleanup-restart", true)
					scope.Repository = repo.Token
				}
				recovered := fixtureAwait(t, h, scope, func(s github.Status) bool { return s.Result != nil })
				if recovered.Result == nil || recovered.Result.CleanupIncomplete || recovered.CleanupCompleted != github.AllCleanup || merges.Load() != 1 || deletes.Load() != 1 || deletionTargets.Load() != 1 {
					t.Fatalf("recovered cleanup: %+v %+v, merges=%d deletes=%d metadata reads=%d", recovered, recovered.Result, merges.Load(), deletes.Load(), deletionTargets.Load())
				}
			}
		})
	}
}

func TestGitHubMergeWorkerAuthorization(t *testing.T) {
	t.Parallel()
	for _, test := range []struct {
		name, field, replacement, rules, failure string
	}{
		{name: "authorized"},
		{name: "closed", field: "state", replacement: `"CLOSED"`, failure: "stale_context"},
		{name: "draft", field: "isDraft", replacement: "true", failure: "stale_context"},
		{name: "head_oid", field: "headRefOid", replacement: `"changed"`, failure: "stale_context"},
		{name: "head_ref", field: "headRefName", replacement: `"changed"`, failure: "stale_context"},
		{name: "head_repo", field: "headRepository", replacement: `{"nameWithOwner":"other/project"}`, failure: "stale_context"},
		{name: "base_ref", field: "baseRefName", replacement: `"elsewhere"`, failure: "stale_context"},
		{name: "wrong_last_oid", field: "commits", replacement: `{"nodes":[{"commit":{"oid":"changed"}}]}`, failure: "merge_not_authorized"},
		{name: "checks_turn_pending_during_rules", failure: "merge_not_authorized"},
		{name: "pending_checks", field: "commits", replacement: `{"nodes":[{"commit":{"oid":"FIXTURE_OID","statusCheckRollup":{"state":"PENDING"}}}]}`, failure: "merge_not_authorized"},
		{name: "method_disabled", field: "squashMergeAllowed", replacement: "false", failure: "merge_not_authorized"},
		{name: "conflicts", field: "mergeable", replacement: `"CONFLICTING"`, failure: "merge_not_authorized"},
		{name: "blocked", field: "mergeStateStatus", replacement: `"BLOCKED"`, failure: "merge_not_authorized"},
		{name: "missing_queue_field", field: "mergeQueueEntry", failure: "mergeQueueAuthorityUnavailable"},
		{name: "auto_merge_enabled", field: "autoMergeRequest", replacement: `{"mergeMethod":"SQUASH"}`, failure: "merge_not_authorized"},
		{name: "queue_entry", field: "mergeQueueEntry", replacement: `{"id":"entry","state":"QUEUED"}`, failure: "merge_not_authorized"},
		{name: "queue", field: "mergeQueue", replacement: `{"configuration":{"mergeMethod":"SQUASH"}}`, failure: "merge_not_authorized"},
		{name: "rules_disallow_method", rules: `[{"type":"pull_request","parameters":{"allowed_merge_methods":["merge"]}}]`, failure: "merge_not_authorized"},
		{name: "rules_require_queue", rules: `[{"type":"merge_queue","parameters":{"merge_method":"SQUASH"}}]`, failure: "mergeQueueAuthorityUnavailable"},
	} {
		t.Run(test.name, func(t *testing.T) {
			t.Parallel()
			f := newGitHubWorkflowFixture(t)
			var reads, rules, writes atomic.Int32
			f.transport = func(r *http.Request) (*http.Response, error) {
				body := fixtureJSON(r)
				switch {
				case r.URL.Path == "/repos/fixture/project/rules/branches/main":
					rules.Add(1)
					if test.rules != "" {
						return fixtureHTTP(200, test.rules)
					}
					return fixtureHTTP(200, "[]")
				case r.URL.Path == "/graphql" && strings.Contains(body, "mutation("):
					writes.Add(1)
					if !strings.Contains(body, `"expectedHeadOid":"`+f.oid+`"`) {
						t.Errorf("write omitted expected head: %s", body)
					}
					return fixtureHTTP(200, `{"data":{"mergePullRequest":{"pullRequest":{"id":"pr-node"}}}}`)
				case r.URL.Path == "/graphql" && strings.Contains(body, "pullRequest(number"):
					if writes.Load() != 0 {
						return fixtureHTTP(200, f.fixturePR("MERGED"))
					}
					reads.Add(1)
					var snapshot struct {
						Data struct {
							Repository map[string]json.RawMessage
						}
					}
					if err := json.Unmarshal([]byte(f.fixturePR("OPEN")), &snapshot); err != nil {
						t.Error(err)
						return fixtureHTTP(500, "{}")
					}
					repository := snapshot.Data.Repository
					var pr map[string]json.RawMessage
					if err := json.Unmarshal(repository["pullRequest"], &pr); err != nil {
						t.Error(err)
						return fixtureHTTP(500, "{}")
					}
					pr["isDraft"] = json.RawMessage("false")
					if strings.Contains(body, "viewerCanEnableAutoMerge") {
						pr["viewerCanEnableAutoMerge"] = json.RawMessage("true")
						for _, key := range []string{"mergeQueue", "mergeQueueEntry", "autoMergeRequest"} {
							pr[key] = json.RawMessage("null")
						}
					}
					if strings.Contains(body, "statusCheckRollup") {
						repository["squashMergeAllowed"] = json.RawMessage("true")
						state := "SUCCESS"
						if test.name == "checks_turn_pending_during_rules" && rules.Load() != 0 {
							state = "PENDING"
						}
						pr["commits"] = json.RawMessage(fmt.Sprintf(`{"nodes":[{"commit":{"oid":%q,"statusCheckRollup":{"state":%q}}}]}`, f.oid, state))
					}
					if _, present := repository[test.field]; present {
						repository[test.field] = json.RawMessage(test.replacement)
					}
					if _, present := pr[test.field]; present {
						if test.replacement == "" {
							delete(pr, test.field)
						} else {
							pr[test.field] = json.RawMessage(strings.ReplaceAll(test.replacement, "FIXTURE_OID", f.oid))
						}
					}
					repository["pullRequest"], _ = json.Marshal(pr)
					response, _ := json.Marshal(snapshot)
					return fixtureHTTP(200, string(response))
				default:
					t.Errorf("unexpected GitHub request: %s %s", r.URL.Path, body)
					return fixtureHTTP(500, "{}")
				}
			}
			h, repo := f.host("epoch", false)
			scope := github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "authorize"}
			input := github.Input{Kind: "merge", Number: 7, ExpectedHost: "github.com", ExpectedRepository: "fixture/project",
				Merge: &github.MergeInput{BaseRef: "refs/heads/main", Mode: "immediate", Method: "squash", HeadRepository: "fixture/project", Head: github.Ref{FullRef: "refs/heads/topic", ObjectID: f.oid}}}
			fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "begin", scope, input))
			done := fixtureAwait(t, h, scope, func(s github.Status) bool { return s.Result != nil })
			if test.failure == "" {
				if done.Result.Outcome != "applied" || writes.Load() != 1 {
					t.Fatalf("authorized merge: %+v, writes=%d", done.Result, writes.Load())
				}
			} else if done.Result.Outcome != "not_applied" || done.Result.Failure != test.failure || writes.Load() != 0 {
				t.Fatalf("guard result: %+v, writes=%d", done.Result, writes.Load())
			}
			if reads.Load() != 1 || rules.Load() != 1 {
				t.Fatalf("pre-write reads: GraphQL=%d, REST=%d; want 1, 1", reads.Load(), rules.Load())
			}
		})
	}
}

func TestGitHubMutationRejectsUnboundSpoofedStaleAndDenied(t *testing.T) {
	t.Parallel()
	f := newGitHubWorkflowFixture(t)
	var reads, writes atomic.Int32
	f.transport = func(r *http.Request) (*http.Response, error) {
		if r.Method == "GET" {
			return fixtureHTTP(200, "[]") // The worker's base rules read.
		}
		if r.URL.Path != "/graphql" || !strings.Contains(fixtureJSON(r), "query(") {
			writes.Add(1)
			return fixtureHTTP(500, "{}")
		}
		reads.Add(1)
		return fixtureHTTP(200, f.fixturePR("OPEN"))
	}
	f.git("remote", "add", "elsewhere", "https://git.example.com/fixture/project.git")
	h, repo := f.host("epoch", false)
	scope := github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "stale"}
	input := github.Input{Kind: "merge", Number: 7, ExpectedHost: "github.com", ExpectedRepository: "fixture/project",
		Merge: &github.MergeInput{BaseRef: "refs/heads/main", Mode: "immediate", Method: "squash", HeadRepository: "fixture/project", Head: github.Ref{FullRef: "refs/heads/topic", ObjectID: f.baseOID}}}
	for _, direct := range []bool{false, true} {
		ctx := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: direct})
		wrong := scope
		wrong.Root = filepath.Dir(wrong.Root)
		if r := fixtureMutationRPC(t, h, ctx, "begin", wrong, input); r.Error == nil || r.Error.Code != "invalid_repository" {
			t.Fatalf("unbound root: %+v", r.Error)
		}
		wrongTarget := input
		wrongTarget.ExpectedHost = "attacker.example"
		if r := fixtureMutationRPC(t, h, ctx, "begin", scope, wrongTarget); r.Error == nil || r.Error.Code != "stale_context" {
			t.Fatalf("spoofed target: %+v", r.Error)
		}
		otherHost, merge := input, *input.Merge
		merge.SwitchTarget = github.Ref{FullRef: "refs/heads/main", ObjectID: f.baseOID}
		merge.SwitchRemote, merge.SwitchRemoteRef = "elsewhere", "refs/heads/main"
		otherHost.Merge = &merge
		if r := fixtureMutationRPC(t, h, ctx, "begin", scope, otherHost); r.Error == nil || r.Error.Code != "stale_context" {
			t.Fatalf("switch to a branch on another host: %+v", r.Error)
		}
		stale := scope
		stale.OperationID = fmt.Sprintf("stale-%t", direct)
		fixtureStatus(t, fixtureMutationRPC(t, h, ctx, "begin", stale, input))
		if done := fixtureAwait(t, h, stale, func(s github.Status) bool { return s.Result != nil }); done.Result.Outcome != "not_applied" || done.Result.Failure != "stale_context" {
			t.Fatalf("stale head: %+v", done.Result)
		}
		h.storage.SetStartupError(storage.ErrUnavailable)
		if r := fixtureMutationRPC(t, h, ctx, "begin", scope, input); r.Error == nil || r.Error.Code != "storage_unavailable" {
			t.Fatalf("denied storage: %+v", r.Error)
		}
		h.storage.SetStartupError(nil)
	}
	// The owner environment is captured once and shared across the mutations for its TTL.
	if reads.Load() != 2 || writes.Load() != 0 || f.environments.Load() != 1 {
		t.Fatalf("rejected requests reached unexpected work, reads=%d writes=%d envs=%d", reads.Load(), writes.Load(), f.environments.Load())
	}
}

func fixtureBeginViaExchange(t *testing.T, h *hostServices, scope github.Scope, input github.Input) {
	t.Helper()
	ctx := context.Background()
	payload, err := json.Marshal(struct {
		github.Scope
		github.Input
	}{scope, input})
	if err != nil || len(payload) <= hostapi.RequestLimit {
		t.Fatalf("expected oversized typed payload: %d %v", len(payload), err)
	}
	call := func(method string, request sshExchangeRequest) sshExchangeReceipt {
		t.Helper()
		data, _ := json.Marshal(request)
		reply := h.execute(ctx, hostapi.Request{Version: 1, ID: "exchange", Identity: &h.identity, Method: "ssh.exchange." + method, Payload: data})
		var receipt sshExchangeReceipt
		if reply.Error != nil || json.Unmarshal(reply.Result, &receipt) != nil || receipt.Error != "" {
			t.Fatalf("exchange %s: %+v %s", method, reply.Error, reply.Result)
		}
		return receipt
	}
	digest := sha256.Sum256(payload)
	entry := call("begin", sshExchangeRequest{Method: "github.mutation.begin", Size: len(payload), Digest: hex.EncodeToString(digest[:])})
	for offset := 0; offset < len(payload); offset += sshExchangeChunk {
		call("append", sshExchangeRequest{ID: entry.ID, Offset: offset, Data: payload[offset:min(offset+sshExchangeChunk, len(payload))]})
	}
	call("submit", sshExchangeRequest{ID: entry.ID})
	deadline := time.Now().Add(10 * time.Second)
	for entry = call("status", sshExchangeRequest{ID: entry.ID}); entry.State != "completed"; entry = call("status", sshExchangeRequest{ID: entry.ID}) {
		if time.Now().After(deadline) {
			t.Fatal("begin exchange pending")
		}
		time.Sleep(10 * time.Millisecond)
	}
	call("release", sshExchangeRequest{ID: entry.ID})
}

func TestGitHubCreateRecoveryDoesNotReplayEffects(t *testing.T) {
	t.Parallel()
	for _, phase := range []github.Phase{github.PublishDispatch, github.Dispatch, github.MetadataDispatch} {
		t.Run(fmt.Sprintf("phase=%d", phase), func(t *testing.T) {
			t.Parallel()
			f := newGitHubWorkflowFixture(t)
			var reads, writes atomic.Int32
			f.transport = func(r *http.Request) (*http.Response, error) {
				body := fixtureJSON(r)
				if r.URL.Path != "/graphql" || r.Method != "POST" || !strings.Contains(body, "query(") {
					writes.Add(1)
					return fixtureHTTP(500, "{}")
				}
				reads.Add(1)
				if strings.Contains(body, "qualifiedName") {
					return fixtureHTTP(200, f.fixtureBranch(f.oid))
				}
				if !strings.Contains(body, `"base":"main"`) || !strings.Contains(body, `"head":"topic"`) {
					t.Errorf("creation recovery lacked the exact base and head refs: %s", body)
				}
				return fixtureHTTP(200, fmt.Sprintf(`{"data":{"repository":{"nameWithOwner":"fixture/project","pullRequests":{"pageInfo":{"hasNextPage":false},"nodes":[
					{"number":8,"state":"CLOSED","baseRefName":"main","headRefName":"topic","headRefOid":%q,"headRepository":{"nameWithOwner":"fixture/project"}},
					{"number":9,"state":"OPEN","baseRefName":"main","headRefName":"topic","headRefOid":%q,"headRepository":{"nameWithOwner":"fixture/project"}},
					{"number":10,"state":"OPEN","baseRefName":"main","headRefName":"topic","headRefOid":%q,"headRepository":{"nameWithOwner":"other/project"}},
					{"number":11,"state":"CLOSED","baseRefName":"main","headRefName":"topic","headRefOid":%q,"headRepository":{"nameWithOwner":"fixture/project"}}]}}}}`,
					f.oid, f.baseOID, f.oid, f.oid))
			}
			previous, _ := f.host("previous", false)
			intent := github.Intent{Version: 1, BaseRef: "refs/heads/main",
				Head: github.Ref{FullRef: "refs/heads/topic", ObjectID: f.oid}, HeadRepository: "fixture/project",
				PreviousPullRequestNumber: 8, MetadataRequested: true}
			if phase == github.MetadataDispatch {
				intent.CreatedPullRequestNumber = 11
			}
			f.seed(previous, "interrupted-create", "create", intent, phase)
			h, repo := f.host("restart", true)
			done := fixtureAwait(t, h, github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "interrupted-create"}, func(s github.Status) bool { return s.Result != nil })
			if writes.Load() != 0 {
				t.Fatalf("recovery replayed %d effects", writes.Load())
			}
			switch phase {
			case github.PublishDispatch:
				if !done.Published || done.Result.Outcome != "not_applied" || reads.Load() != 1 {
					t.Fatalf("push-only receipt: %+v %+v reads=%d", done, done.Result, reads.Load())
				}
			case github.Dispatch, github.MetadataDispatch:
				if done.Result.Outcome != "applied" || done.Result.PullRequestNumber != 11 ||
					!done.Result.MetadataIncomplete || (phase == github.MetadataDispatch && reads.Load() != 0) {
					t.Fatalf("reconciled create: %+v, reads=%d", done.Result, reads.Load())
				}
			}
		})
	}
}

func TestGitHubCreateUsesSelectedBranchWithoutCheckingItOut(t *testing.T) {
	t.Parallel()
	for _, scenario := range []struct {
		name, source string
		deleted      bool
		staleBase    bool
	}{
		{name: "local", source: "refs/heads/topic"},
		{name: "tracking", source: "refs/remotes/origin/topic"},
		{name: "deleted head", source: "refs/heads/topic", deleted: true},
		{name: "stale base", source: "refs/heads/topic", staleBase: true},
	} {
		t.Run(scenario.name, func(t *testing.T) {
			t.Parallel()
			f := newGitHubWorkflowFixture(t)
			liveBase := f.baseOID
			if scenario.staleBase {
				f.git("update-ref", "refs/remotes/origin/main", f.baseOID)
				liveBase = f.git("commit-tree", "main^{tree}", "-p", f.baseOID, "-m", "Advance main")
			}
			f.git("push", "--", f.remoteDir, "topic:topic")
			if scenario.deleted {
				f.git("push", "--", f.remoteDir, ":topic")
			} else {
				f.git("update-ref", "refs/remotes/origin/topic", f.oid)
			}
			f.git("switch", "main")
			var creates atomic.Int32
			f.transport = func(r *http.Request) (*http.Response, error) {
				body := fixtureJSON(r)
				switch {
				case strings.Contains(body, "qualifiedName"):
					if strings.Contains(body, "refs/heads/main") {
						return fixtureHTTP(200, f.fixtureBranch(liveBase))
					}
					if scenario.deleted {
						return fixtureHTTP(200, f.fixtureBranch(""))
					}
					return fixtureHTTP(200, f.fixtureBranch(f.oid))
				case strings.Contains(body, "pullRequests"):
					return fixtureHTTP(200, `{"data":{"repository":{"nameWithOwner":"fixture/project","pullRequests":{"nodes":[],"pageInfo":{"hasNextPage":false}}}}}`)
				case r.Method == "POST" && r.URL.Path == "/repos/fixture/project/pulls":
					creates.Add(1)
					return fixtureHTTP(201, `{"number":7}`)
				default:
					t.Errorf("unexpected request: %s %s", r.Method, r.URL.Path)
					return fixtureHTTP(500, "{}")
				}
			}
			h, repo := f.host("epoch", false)
			scope := github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "create-selected"}
			create := map[string]any{"baseRef": "refs/heads/main", "headRemote": "origin",
				"headRepository": "fixture/project", "head": github.Ref{FullRef: "refs/heads/topic", ObjectID: f.oid},
				"localRef": "refs/heads/topic", "sourceRef": scenario.source, "title": "Selected branch",
				"publish": map[string]string{"plan": "none", "expectedRemoteHead": f.oid}}
			request := map[string]any{
				"root": scope.Root, "repository": scope.Repository, "operationID": scope.OperationID,
				"kind": "create", "expectedHost": "github.com", "expectedRepository": "fixture/project",
				"create": create,
			}
			begin := func() hostapi.Response {
				payload, err := json.Marshal(request)
				if err != nil {
					t.Fatal(err)
				}
				return h.execute(context.Background(), hostapi.Request{
					Version: 1, ID: "request", Identity: &h.identity, Method: "github.mutation.begin", Payload: payload,
				})
			}
			if scenario.staleBase {
				create["baseObjectID"] = f.git("rev-parse", "refs/remotes/origin/main")
				if reply := begin(); reply.Error == nil || reply.Error.Code != "invalid_request" {
					t.Fatalf("obsolete baseObjectID was accepted: %+v", reply)
				}
				delete(create, "baseObjectID")
			}
			fixtureStatus(t, begin())
			done := fixtureAwait(t, h, scope, func(s github.Status) bool { return s.Result != nil })
			if scenario.deleted {
				if done.Result.Failure != "stale_context" || done.Published || creates.Load() != 0 ||
					f.git("ls-remote", "--heads", f.remoteDir, "topic") != "" {
					t.Fatalf("changed publish plan caused effects: %+v", done.Result)
				}
				return
			}
			if done.Result.Outcome != "applied" || done.Published || creates.Load() != 1 ||
				f.git("symbolic-ref", "HEAD") != "refs/heads/main" {
				t.Fatalf("selected branch result: %+v %+v, creates=%d", done, done.Result, creates.Load())
			}
		})
	}
}
