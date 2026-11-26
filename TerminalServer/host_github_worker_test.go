package main

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-remote/gitrepository"
)

type githubRecordingTransport func(*http.Request) (*http.Response, error)

func (f githubRecordingTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	return f(request)
}

type githubWorkflowFixture struct {
	t                  *testing.T
	root, state        string
	remoteDir          string
	oid, baseOID       string
	binaryDir          string
	transport          githubRecordingTransport
	environments       atomic.Int32
	transportCalls     atomic.Int32
	transportFailureAt int32
}

func newGitHubWorkflowFixture(t *testing.T) *githubWorkflowFixture {
	t.Helper()
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	f := &githubWorkflowFixture{t: t, root: root, state: t.TempDir(), remoteDir: t.TempDir(), binaryDir: t.TempDir()}
	f.git("init", "-b", "main")
	f.git("config", "user.name", "Fixture")
	f.git("config", "user.email", "fixture@example.invalid")
	f.git("config", "commit.gpgsign", "false")
	f.git("config", "core.hooksPath", "/dev/null")
	f.git("commit", "--allow-empty", "-m", "main")
	f.baseOID = f.git("rev-parse", "HEAD")
	f.git("switch", "-c", "topic")
	f.git("commit", "--allow-empty", "-m", "topic")
	f.oid = f.git("rev-parse", "HEAD")
	f.git("init", "--bare", f.remoteDir)
	f.git("push", "--", f.remoteDir, "main:main")
	f.git("remote", "add", "origin", "https://github.com/fixture/project.git")
	git, err := exec.LookPath("git")
	if err != nil {
		t.Fatal(err)
	}
	// Keep remote URL resolution real. Only fixture push/fetch replace the
	// network endpoint, and they use actual Git against a local bare repository.
	wrapper := `#!/bin/sh
for arg do
  case "$arg" in
    push) effect=push ;;
    fetch) effect=fetch ;;
    origin)
      case "$effect" in
        push) exec "$FIXTURE_GIT" -C "$FIXTURE_ROOT" push --porcelain "$FIXTURE_REMOTE" "$FIXTURE_SHA:refs/heads/topic" ;;
        fetch) exec "$FIXTURE_GIT" -C "$FIXTURE_ROOT" fetch --no-tags "$FIXTURE_REMOTE" refs/heads/main ;;
      esac ;;
  esac
done
exec "$FIXTURE_GIT" "$@"
`
	if err := os.WriteFile(filepath.Join(f.binaryDir, "git"), []byte(wrapper), 0700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FIXTURE_GIT", git)
	return f
}

func (f *githubWorkflowFixture) git(args ...string) string {
	f.t.Helper()
	out, err := exec.Command("git", append([]string{"-C", f.root}, args...)...).CombinedOutput()
	if err != nil {
		f.t.Fatalf("git %v: %v\n%s", args, err, out)
	}
	return strings.TrimSpace(string(out))
}

func (f *githubWorkflowFixture) host(epoch string, startup bool) (*hostServices, gitrepository.Repository) {
	f.t.Helper()
	service := gitrepository.NewWithOwnerGitHubRuntime(func(_ context.Context, root string) (map[string]string, error) {
		f.environments.Add(1)
		if root != f.root {
			f.t.Errorf("owner environment outside fixture: %s", root)
		}
		return map[string]string{"PATH": f.binaryDir + ":/usr/bin:/bin", "HOME": f.state, "GH_TOKEN": "owner-secret",
			"FIXTURE_GIT": os.Getenv("FIXTURE_GIT"), "FIXTURE_ROOT": f.root, "FIXTURE_REMOTE": f.remoteDir, "FIXTURE_SHA": f.oid}, nil
	}, func(_ map[string]string, _ string) (*http.Transport, error) {
		if f.transportCalls.Add(1) == f.transportFailureAt {
			return nil, errors.New("fixture transport refused before dispatch")
		}
		transport := &http.Transport{}
		transport.RegisterProtocol("https", githubRecordingTransport(func(request *http.Request) (*http.Response, error) {
			if request.URL.Host != "api.github.com" || request.Header.Get("Authorization") != "Bearer owner-secret" {
				f.t.Errorf("unexpected fixture URL or owner authentication: %s", request.URL)
				return nil, errors.New("wrong owner destination")
			}
			return f.transport(request)
		}))
		return transport, nil
	})
	f.t.Cleanup(service.Close)
	h := &hostServices{
		storage: newHostStorage(f.state, false), identity: hostIdentity{"installation", epoch},
		git: newHostGit(), changed: make(chan struct{}), sshExchanges: newSSHExchanges(),
	}
	h.git.service = service
	rs := service.Execute(context.Background(), gitrepository.Request{Method: "git.discover", CWD: f.root}, nil, func(gitrepository.Event) error { return nil })
	if len(rs.Repositories) != 1 || h.storage.startupFailure() != nil {
		f.t.Fatalf("host fixture: %+v %v", rs, h.storage.startupFailure())
	}
	if startup {
		h.recoverGitHubMutationsAtStartup()
	}
	return h, rs.Repositories[0]
}

func fixtureHTTP(status int, body string) (*http.Response, error) {
	return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body))}, nil
}

func (f *githubWorkflowFixture) closeInput() githubMutationInput {
	return githubMutationInput{Kind: "close", Number: 7, ExpectedHost: "github.com", ExpectedRepository: "fixture/project",
		Close: &githubCloseInput{BaseRef: "refs/heads/main", HeadRepository: "fixture/project", Head: githubMutationRef{"refs/heads/topic", f.oid}}}
}

func (f *githubWorkflowFixture) fixturePR(state string) string {
	return fmt.Sprintf(`{"data":{"repository":{"nameWithOwner":"fixture/project","pullRequest":{"id":"pr-node","number":7,"state":%q,"baseRefName":"main","headRefName":"topic","headRefOid":%q,"headRepository":{"nameWithOwner":"fixture/project"},"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN"}}}}`, state, f.oid)
}

func fixtureJSON(request *http.Request) string {
	if request.Body == nil {
		return ""
	}
	data, _ := io.ReadAll(request.Body)
	return string(data)
}

func fixtureMutationRPC(t *testing.T, h *hostServices, ctx context.Context, method string, scope githubMutationScope, input githubMutationInput) hostResponse {
	t.Helper()
	payload, err := json.Marshal(struct {
		githubMutationScope
		githubMutationInput
	}{scope, input})
	if input.Kind == "" {
		payload, err = json.Marshal(scope)
	}
	if err != nil {
		t.Fatal(err)
	}
	return h.execute(ctx, hostRequest{Version: 1, ID: "request", Identity: &h.identity, Method: "github.mutation." + method, Payload: payload})
}

func fixtureStatus(t *testing.T, reply hostResponse) githubMutationStatus {
	t.Helper()
	var status githubMutationStatus
	if reply.Error != nil || json.Unmarshal(reply.Result, &status) != nil {
		t.Fatalf("mutation status: %+v %s", reply.Error, reply.Result)
	}
	return status
}

func fixtureAwait(t *testing.T, h *hostServices, scope githubMutationScope, condition func(githubMutationStatus) bool) githubMutationStatus {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for {
		status := fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "complete", scope, githubMutationInput{}))
		if condition(status) {
			return status
		}
		if time.Now().After(deadline) {
			t.Fatalf("still waiting for mutation: %+v", status)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func (f *githubWorkflowFixture) seed(h *hostServices, id, kind string, intent githubMutationIntent, phase githubMutationPhase) {
	f.t.Helper()
	ctx := context.Background()
	r, admitted, err := h.storage.beginGitHubMutation(ctx, githubMutationRequest{OperationID: id, CheckoutRoot: f.root,
		Host: "github.com", Repository: "fixture/project", Kind: kind, Intent: intent, RequestDigest: sha256.Sum256([]byte(id))})
	if err != nil || !admitted {
		f.t.Fatalf("seed: %t %v", admitted, err)
	}
	if phase != githubMutationAdmitted {
		if _, err = h.storage.advanceGitHubMutation(ctx, id, r.Revision, phase, 0); err != nil {
			f.t.Fatal(err)
		}
	}
}

func TestGitHubMutationBeginRefusesHeldViewerGitLease(t *testing.T) {
	f := newGitHubWorkflowFixture(t)
	f.transport = func(r *http.Request) (*http.Response, error) {
		t.Errorf("busy admission reached GitHub: %s %s", r.Method, r.URL.Path)
		return fixtureHTTP(500, "{}")
	}
	h, repo := f.host("original", false)
	lease := gitLease(t, h.git, repo, "viewer")
	scope := githubMutationScope{repo.Root, repo.Token, "close"}
	ctx := context.Background()
	reply := fixtureMutationRPC(t, h, ctx, "begin", scope, f.closeInput())
	if reply.Error == nil || reply.Error.Code != "busy" {
		t.Fatalf("expected busy while Git lease is held, got %+v", reply)
	}
	receipt := fixtureMutationRPC(t, h, ctx, "complete", scope, githubMutationInput{})
	if receipt.Error == nil || receipt.Error.Code != "unknown_operation" {
		t.Fatalf("busy admission unexpectedly left a receipt: %+v", receipt)
	}
	if f.environments.Load() != 0 {
		t.Fatal("busy admission opened an owner GitHub environment")
	}
	_, code := gitCall(h.git, "git.lease.release", hostGitRequest{
		Owner: "viewer", Repository: repo.Token, Root: repo.Root, Lease: lease,
	})
	if code != "" {
		t.Fatalf("release viewer lease: %s", code)
	}
}

func TestGitHubCloseOwnsRunnerAndLostReply(t *testing.T) {
	for _, direct := range []bool{false, true} {
		t.Run(fmt.Sprintf("direct=%t", direct), func(t *testing.T) {
			f := newGitHubWorkflowFixture(t)
			var writes atomic.Int32
			dispatched := make(chan struct{})
			unblock := make(chan struct{})
			t.Cleanup(func() {
				select {
				case <-unblock:
				default:
					close(unblock)
				}
			})
			f.transport = func(r *http.Request) (*http.Response, error) {
				if r.Method == "POST" && r.URL.Path == "/graphql" {
					return fixtureHTTP(200, f.fixturePR("OPEN"))
				}
				if r.Method == "PATCH" && r.URL.Path == "/repos/fixture/project/pulls/7" && fixtureJSON(r) == `{"state":"closed"}` {
					if writes.Add(1) == 1 {
						close(dispatched)
					}
					<-unblock
					return fixtureHTTP(200, `{"number":7,"state":"closed"}`)
				}
				t.Errorf("unexpected request: %s %s", r.Method, r.URL.Path)
				return fixtureHTTP(500, "{}")
			}
			h, repo := f.host("original", false)
			scope := githubMutationScope{repo.Root, repo.Token, "close"}
			input := f.closeInput()
			ctx, disconnect := context.WithCancel(context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: direct}))
			_ = fixtureMutationRPC(t, h, ctx, "begin", scope, input) // Drop the response.
			disconnect()
			select {
			case <-dispatched:
			case <-time.After(10 * time.Second):
				t.Fatal("close did not dispatch")
			}
			active := fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "recover", scope, githubMutationInput{}))
			if !active.Running || active.Phase != "dispatch" || active.Result != nil {
				t.Fatalf("recovery overlapped the runner: %+v", active)
			}
			retry := fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "begin", scope, input))
			if retry.Revision != active.Revision || !retry.Running || f.environments.Load() != 2 {
				t.Fatalf("exact retry resolved mutable facts again: %+v, envs=%d", retry, f.environments.Load())
			}
			close(unblock)
			receipt := fixtureAwait(t, h, scope, func(s githubMutationStatus) bool { return s.Result != nil })
			if receipt.Result.Outcome != "applied" || writes.Load() != 1 {
				t.Fatalf("close receipt: %+v, writes=%d", receipt.Result, writes.Load())
			}
			f.git("remote", "remove", "origin")
			retried := fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "begin", scope, input))
			if retried.Result == nil || !reflect.DeepEqual(retried.Result, receipt.Result) || writes.Load() != 1 {
				t.Fatalf("lost-reply retry: %+v", retried)
			}
			input.Number++
			conflict := fixtureMutationRPC(t, h, context.Background(), "begin", scope, input)
			if conflict.Error == nil || conflict.Error.Code != "operation_exists" {
				t.Fatalf("different input reused ID: %+v", conflict.Error)
			}
		})
	}
}

func TestGitHubStartupReadRecoveryAndExclusion(t *testing.T) {
	f := newGitHubWorkflowFixture(t)
	var closed atomic.Bool
	var reads, writes atomic.Int32
	f.transport = func(r *http.Request) (*http.Response, error) {
		if r.Method != "POST" || r.URL.Path != "/graphql" || !strings.Contains(fixtureJSON(r), `query(`) {
			writes.Add(1)
			return fixtureHTTP(500, "{}")
		}
		reads.Add(1)
		if closed.Load() {
			return fixtureHTTP(200, f.fixturePR("CLOSED"))
		}
		return fixtureHTTP(200, f.fixturePR("OPEN"))
	}
	previous, _ := f.host("previous", false)
	f.seed(previous, "uncertain", "close", githubMutationIntent{Version: 1, PullRequestNumber: 7}, githubMutationDispatch)
	h, repo := f.host("restart", true)
	scope := githubMutationScope{repo.Root, repo.Token, "uncertain"}
	wait := fixtureAwait(t, h, scope, func(s githubMutationStatus) bool { return !s.Running })
	if wait.Result != nil || wait.Phase != "dispatch" || reads.Load() != 1 {
		t.Fatalf("startup read cleared uncertainty: %+v, reads=%d", wait, reads.Load())
	}
	list := fixtureMutationRPC(t, h, context.Background(), "listUnfinished", githubMutationScope{Root: repo.Root, Repository: repo.Token}, githubMutationInput{})
	if list.Error != nil || !strings.Contains(string(list.Result), "uncertain") {
		t.Fatalf("unfinished operation missing: %+v %s", list.Error, list.Result)
	}
	scope.OperationID = "competing"
	input := f.closeInput()
	compete := fixtureMutationRPC(t, h, context.Background(), "begin", scope, input)
	if compete.Error == nil || compete.Error.Code != "busy" {
		t.Fatalf("uncertain row lost exclusion: %+v", compete.Error)
	}
	scope.OperationID = "uncertain"
	closed.Store(true)
	fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "recover", scope, githubMutationInput{}))
	receipt := fixtureAwait(t, h, scope, func(s githubMutationStatus) bool { return s.Result != nil })
	if receipt.Result.Outcome != "applied" || reads.Load() != 2 || writes.Load() != 0 {
		t.Fatalf("recovery: %+v, reads=%d writes=%d", receipt.Result, reads.Load(), writes.Load())
	}

	f.seed(h, "admitted", "close", githubMutationIntent{Version: 1, PullRequestNumber: 7}, githubMutationAdmitted)
	h, repo = f.host("restart-2", true)
	scope = githubMutationScope{repo.Root, repo.Token, "admitted"}
	receipt = fixtureAwait(t, h, scope, func(s githubMutationStatus) bool { return s.Result != nil })
	if receipt.Result.Outcome != "not_applied" || reads.Load() != 2 || writes.Load() != 0 {
		t.Fatalf("undispatched recovery called GitHub: %+v", receipt.Result)
	}
}

func TestGitHubCloseVerifiesDeletedHeadRepository(t *testing.T) {
	for _, deleted := range []bool{true, false} {
		t.Run(fmt.Sprintf("deleted=%t", deleted), func(t *testing.T) {
			f := newGitHubWorkflowFixture(t)
			var writes atomic.Int32
			f.transport = func(r *http.Request) (*http.Response, error) {
				if r.URL.Path == "/graphql" {
					pr := f.fixturePR("OPEN")
					if deleted {
						pr = strings.Replace(pr, `"headRepository":{"nameWithOwner":"fixture/project"}`, `"headRepository":null`, 1)
					}
					return fixtureHTTP(200, pr)
				}
				writes.Add(1)
				return fixtureHTTP(200, `{"number":7,"state":"closed"}`)
			}
			h, repo := f.host("epoch", false)
			scope := githubMutationScope{repo.Root, repo.Token, "close-deleted-head"}
			input := f.closeInput()
			input.Close.HeadRepository = ""
			fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "begin", scope, input))
			done := fixtureAwait(t, h, scope, func(s githubMutationStatus) bool { return s.Result != nil })
			if deleted && (done.Result.Outcome != "applied" || writes.Load() != 1) ||
				!deleted && (done.Result.Failure != "stale_context" || writes.Load() != 0) {
				t.Fatalf("wrong close result: %+v, writes=%d", done.Result, writes.Load())
			}
		})
	}
}

type githubCheckoutValidationCounter struct {
	*gitrepository.Service
	validates, opens int
}

func (c *githubCheckoutValidationCounter) ValidateCheckoutBinding(ctx context.Context, token, root string) bool {
	c.validates++
	return c.Service.ValidateCheckoutBinding(ctx, token, root)
}

func (c *githubCheckoutValidationCounter) OpenGitHubMutationCheckout(ctx context.Context, token, root string) (*gitrepository.GitHubMutationCheckout, string) {
	c.opens++
	return c.Service.OpenGitHubMutationCheckout(ctx, token, root)
}

func TestGitHubJournalCheckoutValidation(t *testing.T) {
	f := newGitHubWorkflowFixture(t)
	h, repo := f.host("epoch", false)
	counter := &githubCheckoutValidationCounter{Service: h.git.service.(*gitrepository.Service)}
	h.git.service = counter

	for _, method := range []string{"listUnfinished", "recover", "progress", "complete"} {
		t.Run(method, func(t *testing.T) {
			scope := githubMutationScope{Root: filepath.Dir(repo.Root), Repository: repo.Token, OperationID: "unknown"}
			if method == "listUnfinished" {
				scope.OperationID = ""
			}
			counter.validates, counter.opens = 0, 0
			reply := fixtureMutationRPC(t, h, context.Background(), method, scope, githubMutationInput{})
			if reply.Error == nil || reply.Error.Code != "invalid_repository" {
				t.Fatalf("invalid checkout: %+v", reply)
			}
			wantValidates, wantOpens := 1, 0
			if method == "listUnfinished" || method == "recover" {
				wantValidates, wantOpens = 0, 1
			}
			if counter.validates != wantValidates || counter.opens != wantOpens {
				t.Fatalf("checkout checks: validate=%d open=%d; want %d, %d", counter.validates, counter.opens, wantValidates, wantOpens)
			}
		})
	}
}
