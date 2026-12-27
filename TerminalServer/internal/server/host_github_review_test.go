package server

import (
	"context"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-terminal-server/internal/github"
)

func TestGitHubDefinitiveHTTPFailureReleasesRepository(t *testing.T) {
	t.Parallel()
	f := newGitHubWorkflowFixture(t)
	f.transportFailureAt = 2
	var reads atomic.Int32
	f.transport = func(r *http.Request) (*http.Response, error) {
		reads.Add(1)
		if r.Method != "POST" || r.URL.Path != "/graphql" {
			t.Error("the failed write reached the recording transport")
		}
		return fixtureHTTP(200, f.fixturePR("OPEN"))
	}
	h, repo := f.host("epoch", false)
	scope := github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "failed-close"}
	fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "begin", scope, f.closeInput()))
	done := fixtureAwait(t, h, scope, func(s github.Status) bool { return !s.Running })
	if done.Result == nil || done.Result.Outcome != "not_applied" || reads.Load() != 1 {
		t.Fatalf("pre-dispatch failure retained exclusion or attempted recovery: %+v, reads=%d", done.Result, reads.Load())
	}
}

func TestGitHubCreatePublishRefusal(t *testing.T) {
	t.Parallel()
	for _, name := range []string{"push rejected", "different head repository", "different push address"} {
		wrongHead := name == "different head repository"
		t.Run(name, func(t *testing.T) {
			f := newGitHubWorkflowFixture(t)
			if name == "different push address" {
				f.git("remote", "set-url", "--push", "origin", t.TempDir())
			}
			if err := os.WriteFile(filepath.Join(f.remoteDir, "hooks", "pre-receive"), []byte("#!/bin/sh\nexit 1\n"), 0700); err != nil {
				t.Fatal(err)
			}
			var calls atomic.Int32
			f.transport = func(r *http.Request) (*http.Response, error) {
				calls.Add(1)
				body := fixtureJSON(r)
				switch {
				case wrongHead && r.URL.Path == "/graphql" && strings.Contains(body, `"query":"query(`):
					return fixtureHTTP(200, f.fixtureBranch("")) // Asks whether the remote was renamed.
				case r.URL.Path == "/graphql" && strings.Contains(body, "qualifiedName"):
					if strings.Contains(body, "refs/heads/main") {
						return fixtureHTTP(200, f.fixtureBranch(f.baseOID))
					}
					return fixtureHTTP(200, f.fixtureBranch(""))
				case r.URL.Path == "/graphql" && strings.Contains(body, "pullRequests"):
					return fixtureHTTP(200, `{"data":{"repository":{"nameWithOwner":"fixture/project","pullRequests":{"nodes":[],"pageInfo":{"hasNextPage":false}}}}}`)
				default:
					t.Error("a PR write dispatched after a rejected publish")
					return fixtureHTTP(500, "{}")
				}
			}
			h, repo := f.host("epoch", false)
			scope := github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "publish-refused"}
			head := "fixture/project"
			if wrongHead {
				head = "fixture/other"
			}
			input := github.Input{Kind: "create", ExpectedHost: "github.com", ExpectedRepository: "fixture/project",
				Create: &github.CreateInput{Publish: github.CreatePublish{Plan: "publish", ExpectedRemoteHead: new("")}, BaseRef: "refs/heads/main", HeadRemote: "origin", HeadRepository: head,
					Head: github.Ref{FullRef: "refs/heads/topic", ObjectID: f.oid}, LocalRef: "refs/heads/topic", Title: "Fixture"}}
			reply := fixtureMutationRPC(t, h, context.Background(), "begin", scope, input)
			if wrongHead {
				if reply.Error == nil || reply.Error.Code != "stale_context" || calls.Load() != 1 {
					t.Fatalf("wrong head repository: %+v, GitHub calls=%d", reply.Error, calls.Load())
				}
				return
			}
			fixtureStatus(t, reply)
			done := fixtureAwait(t, h, scope, func(s github.Status) bool { return !s.Running })
			if done.Result == nil || done.Result.Outcome != "not_applied" || done.Published || calls.Load() != 3 {
				t.Fatalf("rejected push: %+v published=%t, GitHub calls=%d", done.Result, done.Published, calls.Load())
			}
			if name == "different push address" {
				if done.Result.Failure != "push_address" {
					t.Fatalf("a push to another address: %+v", done.Result)
				}
				return
			}
			if done.Result.Failure != "push_failed" || done.Result.Message != "pre-receive hook declined" {
				t.Fatalf("rejected push lost Git's reason: %+v", done.Result)
			}
			input.Create.HeadRepository = "fixture/other"
			retry := fixtureMutationRPC(t, h, context.Background(), "begin", scope, input)
			if retry.Error == nil || retry.Error.Code != "operation_exists" {
				t.Fatalf("changed head repository reused the request fingerprint: %+v", retry.Error)
			}
		})
	}
}

func TestGitHubCloseRequiresMatchingBinding(t *testing.T) {
	t.Parallel()
	f := newGitHubWorkflowFixture(t)
	f.transport = func(r *http.Request) (*http.Response, error) {
		if r.Method != "POST" || r.URL.Path != "/graphql" {
			t.Error("close dispatched without a matching binding")
		}
		return fixtureHTTP(200, f.fixturePR("OPEN"))
	}
	h, repo := f.host("epoch", false)
	scope := github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "close"}
	input := f.closeInput()
	input.Close = nil
	ctx := context.Background()
	reply := fixtureMutationRPC(t, h, ctx, "begin", scope, input)
	if reply.Error == nil || reply.Error.Code != "invalid_request" {
		t.Fatalf("accepted close without binding: %+v", reply.Error)
	}
	input = f.closeInput()
	input.Close.Head.ObjectID = f.baseOID
	fixtureStatus(t, fixtureMutationRPC(t, h, ctx, "begin", scope, input))
	done := fixtureAwait(t, h, scope, func(s github.Status) bool { return s.Result != nil })
	if done.Result.Outcome != "not_applied" || done.Result.Failure != "stale_context" {
		t.Fatalf("stale close binding: %+v", done.Result)
	}
}

func TestGitHubCleanupRefMustBePRHead(t *testing.T) {
	t.Parallel()
	f := newGitHubWorkflowFixture(t)
	f.git("branch", "alias", f.oid)
	f.transport = func(r *http.Request) (*http.Response, error) {
		return fixtureHTTP(200, f.fixturePR("MERGED"))
	}
	h, repo := f.host("epoch", false)
	proposed := github.Ref{FullRef: "refs/heads/alias", ObjectID: f.oid}
	head := github.Ref{FullRef: "refs/heads/topic", ObjectID: f.oid}
	scope := github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "cleanup"}
	input := github.Input{Kind: "merge", Number: 7, ExpectedHost: "github.com", ExpectedRepository: "fixture/project",
		Merge: &github.MergeInput{BaseRef: "refs/heads/main", Head: head, HeadRepository: "fixture/project",
			Mode: "immediate", Method: "squash", DeleteLocalHead: proposed}}
	ctx := context.Background()
	// Recover an intent written by an older server, regardless of begin validation.
	f.seed(h, scope.OperationID, "merge", github.Intent{Version: 1, PullRequestNumber: 7, Head: head,
		HeadRepository: "fixture/project", BaseRef: "refs/heads/main", MergeMode: "immediate", MergeMethod: "squash",
		Cleanup: github.Cleanup{LocalHead: proposed}}, github.CleanupPending)
	fixtureStatus(t, fixtureMutationRPC(t, h, ctx, "recover", scope, github.Input{}))
	fixtureAwait(t, h, scope, func(s github.Status) bool { return !s.Running })
	if got := f.git("for-each-ref", "--format=%(objectname)", "refs/heads/alias"); got != f.oid {
		t.Fatal("recovery deleted a local branch other than the PR head")
	}
	scope.OperationID = "invalid-cleanup"
	reply := fixtureMutationRPC(t, h, ctx, "begin", scope, input)
	if reply.Error == nil || reply.Error.Code != "invalid_request" {
		t.Fatalf("begin accepted unrelated local deletion: %+v", reply.Error)
	}
}

func TestGitHubRecoverFromAlternateCheckout(t *testing.T) {
	t.Parallel()
	t.Run("local and remote pending", func(t *testing.T) { testGitHubRecoverFromAlternateCheckout(t, true) })
	t.Run("remote pending", func(t *testing.T) { testGitHubRecoverFromAlternateCheckout(t, false) })
}

func testGitHubRecoverFromAlternateCheckout(t *testing.T, deleteLocal bool) {
	old := newGitHubWorkflowFixture(t)
	h, _ := old.host("old", false)
	head := github.Ref{FullRef: "refs/heads/topic", ObjectID: old.oid}
	cleanup := github.Cleanup{DeleteRemoteHead: true}
	if deleteLocal {
		cleanup.LocalHead = head
	}
	old.seed(h, "merge", "merge", github.Intent{Version: 1, PullRequestNumber: 7, Head: head,
		HeadRepository: "fixture/project", BaseRef: "refs/heads/main", MergeMode: "immediate", MergeMethod: "squash",
		Cleanup: cleanup}, github.Dispatch)
	if err := os.Rename(old.root, filepath.Join(t.TempDir(), "moved")); err != nil {
		t.Fatal(err)
	}
	f := newGitHubWorkflowFixture(t)
	f.git("branch", "kept", f.oid)
	f.state = old.state
	var deletes atomic.Int32
	f.transport = func(r *http.Request) (*http.Response, error) {
		if r.Method == "DELETE" {
			deletes.Add(1)
			return nil, io.ErrUnexpectedEOF
		}
		query := fixtureJSON(r)
		if r.Method != "POST" || r.URL.Path != "/graphql" || !strings.Contains(query, "query(") {
			t.Error("recovery attempted an unexpected request")
		}
		if strings.Contains(query, "qualifiedName") {
			return fixtureHTTP(200, old.fixtureBranch(old.oid))
		}
		return fixtureHTTP(200, old.fixturePR("MERGED"))
	}
	h, repo := f.host("new", false)
	scope := github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "merge"}
	ctx := context.Background()
	deadline := time.Now().Add(3 * time.Second)
	for {
		status := fixtureStatus(t, fixtureMutationRPC(t, h, ctx, "recover", scope, github.Input{}))
		if status.Result != nil {
			if status.Result.Outcome != "applied" || status.CleanupCompleted != 0 || !status.Result.CleanupIncomplete || status.Result.Message == "" {
				t.Fatalf("missing checkout receipt: %+v", status.Result)
			}
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("alternate checkout recovery retained the exclusion")
		}
		time.Sleep(20 * time.Millisecond)
	}
	if got := deletes.Load(); got != 0 {
		t.Fatalf("recovery dispatched %d remote branch deletions with the original checkout missing", got)
	}
	if f.git("symbolic-ref", "HEAD") != "refs/heads/topic" {
		t.Fatal("cleanup altered the requesting checkout")
	}
}
