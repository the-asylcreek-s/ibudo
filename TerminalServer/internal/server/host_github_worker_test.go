package server

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-remote/gitrepository"
	"ibudo-remote/toolpath"

	"ibudo-terminal-server/internal/git"
	"ibudo-terminal-server/internal/github"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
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
	gitPath            string
	transport          githubRecordingTransport
	environments       atomic.Int32
	transportCalls     atomic.Int32
	transportFailureAt int32
}

type githubWorkflowTemplate struct {
	dir, root, remote, binaryDir string
	oid, baseOID, gitPath        string
	err                          error
}

var (
	githubTemplateOnce sync.Once
	githubTemplate     githubWorkflowTemplate
)

func TestMain(m *testing.M) {
	// Keep tests off the developer's login shell: use the PATH this process already has.
	toolpath.Default = &toolpath.Resolver{Path: func(context.Context) (string, error) { return os.Getenv("PATH"), nil }}
	// Every cached session commit in the suite must equal a fresh read.
	sessionCacheCheckForTesting = func(cached, fresh sessionSnapshot) {
		if !reflect.DeepEqual(cached, fresh) {
			cachedJSON, _ := json.Marshal(cached)
			freshJSON, _ := json.Marshal(fresh)
			panic(fmt.Sprintf("session cache diverged from the database:\ncached: %s\nfresh:  %s", cachedJSON, freshJSON))
		}
	}
	code := m.Run()
	if githubTemplate.dir != "" {
		_ = os.RemoveAll(githubTemplate.dir)
	}
	os.Exit(code)
}

func loadGitHubWorkflowTemplate() githubWorkflowTemplate {
	githubTemplateOnce.Do(func() {
		dir, err := os.MkdirTemp("", "ibudo-github-fixture-*")
		if err != nil {
			githubTemplate.err = err
			return
		}
		githubTemplate.dir = dir
		root := filepath.Join(dir, "root")
		remote := filepath.Join(dir, "remote")
		binaryDir := filepath.Join(dir, "bin")
		for _, p := range []string{root, remote, binaryDir} {
			if err := os.MkdirAll(p, 0700); err != nil {
				githubTemplate.err = err
				return
			}
		}
		runGit := func(args ...string) (string, error) {
			out, err := exec.Command("git", append([]string{"-C", root}, args...)...).CombinedOutput()
			if err != nil {
				return "", fmt.Errorf("git %v: %w\n%s", args, err, out)
			}
			return strings.TrimSpace(string(out)), nil
		}
		for _, args := range [][]string{
			{"init", "-b", "main"},
			{"config", "user.name", "Fixture"},
			{"config", "user.email", "fixture@example.invalid"},
			{"config", "commit.gpgsign", "false"},
			{"config", "core.hooksPath", "/dev/null"},
			{"commit", "--allow-empty", "-m", "main"},
		} {
			if _, err := runGit(args...); err != nil {
				githubTemplate.err = err
				return
			}
		}
		baseOID, err := runGit("rev-parse", "HEAD")
		if err != nil {
			githubTemplate.err = err
			return
		}
		for _, args := range [][]string{
			{"switch", "-c", "topic"},
			{"commit", "--allow-empty", "-m", "topic"},
		} {
			if _, err := runGit(args...); err != nil {
				githubTemplate.err = err
				return
			}
		}
		oid, err := runGit("rev-parse", "HEAD")
		if err != nil {
			githubTemplate.err = err
			return
		}
		for _, args := range [][]string{
			{"init", "--bare", remote},
			{"push", "--", remote, "main:main"},
			{"remote", "add", "origin", "https://github.com/fixture/project.git"},
		} {
			if _, err := runGit(args...); err != nil {
				githubTemplate.err = err
				return
			}
		}
		git, err := exec.LookPath("git")
		if err != nil {
			githubTemplate.err = err
			return
		}
		// Apple's /usr/bin/git is a launcher that forks xcodebuild, which the read sandbox
		// forbids. The product swaps it for the real binary; this wrapper must do the same.
		if git == "/usr/bin/git" {
			found, err := exec.Command("/usr/bin/xcrun", "--find", "git").Output()
			if err != nil {
				githubTemplate.err = err
				return
			}
			git = strings.TrimSpace(string(found))
		}
		// Keep remote URL resolution real. Only fixture push/fetch replace the
		// network endpoint, and they use actual Git against a local bare repository.
		wrapper := `#!/bin/sh
for arg do
  case "$arg" in
    push) effect=push ;;
    fetch) effect=fetch ;;
    origin|fork)
      case "$effect" in
        push) exec "$FIXTURE_GIT" -C "$FIXTURE_ROOT" push --porcelain "$FIXTURE_REMOTE" "$FIXTURE_SHA:refs/heads/topic" ;;
        fetch) exec "$FIXTURE_GIT" -C "$FIXTURE_ROOT" fetch --no-tags "$FIXTURE_REMOTE" refs/heads/main ;;
      esac ;;
  esac
done
exec "$FIXTURE_GIT" "$@"
`
		if err := os.WriteFile(filepath.Join(binaryDir, "git"), []byte(wrapper), 0700); err != nil {
			githubTemplate.err = err
			return
		}
		githubTemplate.root = root
		githubTemplate.remote = remote
		githubTemplate.binaryDir = binaryDir
		githubTemplate.baseOID = baseOID
		githubTemplate.oid = oid
		githubTemplate.gitPath = git
	})
	return githubTemplate
}

func copyFixtureDir(t *testing.T, src, dst string) {
	t.Helper()
	err := filepath.WalkDir(src, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(src, path)
		if err != nil {
			return err
		}
		target := filepath.Join(dst, rel)
		if d.IsDir() {
			return os.MkdirAll(target, 0700)
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		return os.WriteFile(target, data, info.Mode().Perm())
	})
	if err != nil {
		t.Fatal(err)
	}
}

func newGitHubWorkflowFixture(t *testing.T) *githubWorkflowFixture {
	t.Helper()
	tmpl := loadGitHubWorkflowTemplate()
	if tmpl.err != nil {
		t.Fatal(tmpl.err)
	}
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	remoteDir := t.TempDir()
	copyFixtureDir(t, tmpl.root, root)
	copyFixtureDir(t, tmpl.remote, remoteDir)
	return &githubWorkflowFixture{
		t:         t,
		root:      root,
		state:     t.TempDir(),
		remoteDir: remoteDir,
		oid:       tmpl.oid,
		baseOID:   tmpl.baseOID,
		binaryDir: tmpl.binaryDir,
		gitPath:   tmpl.gitPath,
	}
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
			"FIXTURE_GIT": f.gitPath, "FIXTURE_ROOT": f.root, "FIXTURE_REMOTE": f.remoteDir, "FIXTURE_SHA": f.oid}, nil
	}, func(_ map[string]string, _ string) (*http.Transport, error) {
		transport := &http.Transport{}
		// The owner checks the proxy before each request, so a refusal here
		// fails that request before dispatch.
		transport.Proxy = func(*http.Request) (*url.URL, error) {
			if f.transportCalls.Add(1) == f.transportFailureAt {
				return nil, errors.New("fixture transport refused before dispatch")
			}
			return nil, nil
		}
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
	// The fixture's git wrapper is found through the resolver, not the owner environment.
	service.SetToolsForTesting(&toolpath.Resolver{Path: func(context.Context) (string, error) {
		return f.binaryDir + ":/usr/bin:/bin", nil
	}})
	h := &hostServices{
		storage: storage.New(f.state, false), identity: hostapi.Identity{ServerID: "installation", Epoch: epoch},
		git: git.New(), changed: make(chan struct{}), sshExchanges: newSSHExchanges(),
	}
	h.git.Executor = service
	h.github = github.NewService(h.storage, h.git, nil, func() { h.invalidate(hostapi.DomainGitHub) })
	rs := service.Execute(context.Background(), gitrepository.Request{Method: "git.discover", CWD: f.root}, nil, func(gitrepository.Event) error { return nil })
	if len(rs.Repositories) != 1 || h.storage.StartupFailure() != nil {
		f.t.Fatalf("host fixture: %+v %v", rs, h.storage.StartupFailure())
	}
	if startup {
		h.github.RecoverAtStartup()
	}
	return h, rs.Repositories[0]
}

// renameRepository leaves the remote with the name the repository had before. Like GitHub, GraphQL
// answers to that name with the new one and REST redirects it.
func (f *githubWorkflowFixture) renameRepository() {
	f.t.Helper()
	f.git("remote", "set-url", "origin", "https://github.com/fixture/former.git")
	project := f.transport
	f.transport = func(r *http.Request) (*http.Response, error) {
		body := fixtureJSON(r)
		r.Body = io.NopCloser(strings.NewReader(body))
		switch {
		case strings.Contains(r.URL.Path, "former"):
			return fixtureHTTP(301, "")
		case strings.Contains(body, `"name":"former"`):
			return fixtureHTTP(200, `{"data":{"repository":{"nameWithOwner":"fixture/project"}}}`)
		}
		return project(r)
	}
}

func fixtureHTTP(status int, body string) (*http.Response, error) {
	return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body))}, nil
}

func (f *githubWorkflowFixture) closeInput() github.Input {
	return github.Input{Kind: "close", Number: 7, ExpectedHost: "github.com", ExpectedRepository: "fixture/project",
		Close: &github.CloseInput{BaseRef: "refs/heads/main", HeadRepository: "fixture/project", Head: github.Ref{FullRef: "refs/heads/topic", ObjectID: f.oid}}}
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

func fixtureMutationRPC(t *testing.T, h *hostServices, ctx context.Context, method string, scope github.Scope, input github.Input) hostapi.Response {
	t.Helper()
	payload, err := json.Marshal(struct {
		github.Scope
		github.Input
	}{scope, input})
	if input.Kind == "" {
		payload, err = json.Marshal(scope)
	}
	if err != nil {
		t.Fatal(err)
	}
	return h.execute(ctx, hostapi.Request{Version: 1, ID: "request", Identity: &h.identity, Method: "github.mutation." + method, Payload: payload})
}

func fixtureStatus(t *testing.T, reply hostapi.Response) github.Status {
	t.Helper()
	var status github.Status
	if reply.Error != nil || json.Unmarshal(reply.Result, &status) != nil {
		t.Fatalf("mutation status: %+v %s", reply.Error, reply.Result)
	}
	return status
}

func fixtureAwait(t *testing.T, h *hostServices, scope github.Scope, condition func(github.Status) bool) github.Status {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for {
		status := fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "complete", scope, github.Input{}))
		if condition(status) {
			return status
		}
		if time.Now().After(deadline) {
			t.Fatalf("still waiting for mutation: %+v", status)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func (f *githubWorkflowFixture) seed(h *hostServices, id, kind string, intent github.Intent, phase github.Phase) {
	f.t.Helper()
	ctx := context.Background()
	r, admitted, err := github.Begin(ctx, h.storage, github.Request{OperationID: id, CheckoutRoot: f.root,
		Host: "github.com", Repository: "fixture/project", Kind: kind, Intent: intent, RequestDigest: sha256.Sum256([]byte(id))})
	if err != nil || !admitted {
		f.t.Fatalf("seed: %t %v", admitted, err)
	}
	if phase != github.Admitted {
		if _, err = github.Advance(ctx, h.storage, id, r.Revision, phase, 0); err != nil {
			f.t.Fatal(err)
		}
	}
}

func TestGitHubMutationBeginRefusesHeldViewerGitLease(t *testing.T) {
	t.Parallel()
	f := newGitHubWorkflowFixture(t)
	f.transport = func(r *http.Request) (*http.Response, error) {
		t.Errorf("busy admission reached GitHub: %s %s", r.Method, r.URL.Path)
		return fixtureHTTP(500, "{}")
	}
	h, repo := f.host("original", false)
	lease := gitLease(t, h.git, repo, "viewer")
	scope := github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "close"}
	ctx := context.Background()
	reply := fixtureMutationRPC(t, h, ctx, "begin", scope, f.closeInput())
	if reply.Error == nil || reply.Error.Code != "busy" {
		t.Fatalf("expected busy while Git lease is held, got %+v", reply)
	}
	receipt := fixtureMutationRPC(t, h, ctx, "complete", scope, github.Input{})
	if receipt.Error == nil || receipt.Error.Code != "unknown_operation" {
		t.Fatalf("busy admission unexpectedly left a receipt: %+v", receipt)
	}
	if f.environments.Load() != 0 {
		t.Fatal("busy admission opened an owner GitHub environment")
	}
	_, code := gitCall(h.git, "git.lease.release", git.Request{
		Owner: "viewer", Repository: repo.Token, Root: repo.Root, Lease: lease,
	})
	if code != "" {
		t.Fatalf("release viewer lease: %s", code)
	}
}

func TestGitHubCloseOwnsRunnerAndLostReply(t *testing.T) {
	t.Parallel()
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
			scope := github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "close"}
			input := f.closeInput()
			ctx, disconnect := context.WithCancel(context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: direct}))
			_ = fixtureMutationRPC(t, h, ctx, "begin", scope, input) // Drop the response.
			disconnect()
			select {
			case <-dispatched:
			case <-time.After(10 * time.Second):
				t.Fatal("close did not dispatch")
			}
			active := fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "recover", scope, github.Input{}))
			if !active.Running || active.Phase != "dispatch" || active.Result != nil {
				t.Fatalf("recovery overlapped the runner: %+v", active)
			}
			retry := fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "begin", scope, input))
			// The first begin captured the owner environment; the retry shares it, and the
			// unchanged revision shows it did not run again.
			if retry.Revision != active.Revision || !retry.Running || f.environments.Load() != 1 {
				t.Fatalf("exact retry resolved mutable facts again: %+v, envs=%d", retry, f.environments.Load())
			}
			close(unblock)
			receipt := fixtureAwait(t, h, scope, func(s github.Status) bool { return s.Result != nil })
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
	t.Parallel()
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
	f.seed(previous, "uncertain", "close", github.Intent{Version: 1, PullRequestNumber: 7}, github.Dispatch)
	h, repo := f.host("restart", true)
	scope := github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "uncertain"}
	wait := fixtureAwait(t, h, scope, func(s github.Status) bool { return !s.Running })
	if wait.Result != nil || wait.Phase != "dispatch" || reads.Load() != 1 {
		t.Fatalf("startup read cleared uncertainty: %+v, reads=%d", wait, reads.Load())
	}
	list := fixtureMutationRPC(t, h, context.Background(), "listUnfinished", github.Scope{Root: repo.Root, Repository: repo.Token}, github.Input{})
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
	fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "recover", scope, github.Input{}))
	receipt := fixtureAwait(t, h, scope, func(s github.Status) bool { return s.Result != nil })
	if receipt.Result.Outcome != "applied" || reads.Load() != 2 || writes.Load() != 0 {
		t.Fatalf("recovery: %+v, reads=%d writes=%d", receipt.Result, reads.Load(), writes.Load())
	}

	f.seed(h, "admitted", "close", github.Intent{Version: 1, PullRequestNumber: 7}, github.Admitted)
	h, repo = f.host("restart-2", true)
	scope = github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "admitted"}
	receipt = fixtureAwait(t, h, scope, func(s github.Status) bool { return s.Result != nil })
	if receipt.Result.Outcome != "not_applied" || reads.Load() != 2 || writes.Load() != 0 {
		t.Fatalf("undispatched recovery called GitHub: %+v", receipt.Result)
	}
}

func TestGitHubCloseVerifiesDeletedHeadRepository(t *testing.T) {
	t.Parallel()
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
			scope := github.Scope{Root: repo.Root, Repository: repo.Token, OperationID: "close-deleted-head"}
			input := f.closeInput()
			input.Close.HeadRepository = ""
			fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "begin", scope, input))
			done := fixtureAwait(t, h, scope, func(s github.Status) bool { return s.Result != nil })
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
