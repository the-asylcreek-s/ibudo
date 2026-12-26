package remotegithub

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-remote/internal/remotegit"
)

type readCounters struct {
	resolves, transports, graphQL, rules atomic.Int32
	status                               atomic.Int32
	baseRef                              atomic.Value // string reported by the pull request
}

// readFixture serves GitHub from memory and counts what a read costs.
func readFixture(t *testing.T) (*Service, remotegit.Request, *readCounters) {
	t.Helper()
	s, binding := fixture(t)
	readGit(t, binding.Root, "remote", "add", "origin", "https://github.com/test/base.git")
	counters := &readCounters{}
	counters.status.Store(200)
	counters.baseRef.Store("main")
	s.resolve = func(context.Context, string, map[string]string) (map[string]string, error) {
		counters.resolves.Add(1)
		return map[string]string{"PATH": "/usr/bin:/bin", "GH_TOKEN": "synthetic"}, nil
	}
	s.transport = func(map[string]string, string) (*http.Transport, error) {
		counters.transports.Add(1)
		transport := &http.Transport{}
		transport.RegisterProtocol("https", recordingGitHub(func(r *http.Request) (*http.Response, error) {
			body := ""
			switch {
			case strings.HasSuffix(r.URL.Path, "/graphql"):
				counters.graphQL.Add(1)
				base := counters.baseRef.Load().(string)
				var query struct {
					Variables struct{ Owner, Name string }
				}
				if err := json.NewDecoder(r.Body).Decode(&query); err != nil {
					return nil, err
				}
				name := query.Variables.Owner + "/" + query.Variables.Name
				body = `{"data":{"repository":{"nameWithOwner":"` + name + `","pullRequest":{"number":7,"baseRefName":"` + base + `"}}}}`
			case strings.Contains(r.URL.Path, "/rules/branches/"):
				counters.rules.Add(1)
				body = `[{"type":"required_linear_history"}]`
			}
			return &http.Response{StatusCode: int(counters.status.Load()), Body: io.NopCloser(strings.NewReader(body))}, nil
		}))
		return transport, nil
	}
	return s, binding, counters
}

func TestReadsShareOneContextUntilItExpires(t *testing.T) {
	t.Parallel()
	s, binding, counters := readFixture(t)
	now := time.Now()
	s.reads.now = func() time.Time { return now }
	s.network.now = func() time.Time { return now }
	ctx := context.Background()
	request := ReadRequest{Root: binding.Root, Repository: binding.Repository, Number: 7}

	var group sync.WaitGroup
	for range 6 {
		group.Add(1)
		go func() {
			defer group.Done()
			if _, code := s.Read(ctx, "github.pr.detail", request); code != "" {
				t.Error(code)
			}
		}()
	}
	group.Wait()
	if _, code := s.Read(ctx, "github.pr.detail", request); code != "" {
		t.Fatal(code)
	}
	if counters.resolves.Load() != 1 || counters.transports.Load() != 1 || counters.graphQL.Load() != 7 {
		t.Fatalf("reads did not share: resolves=%d transports=%d requests=%d",
			counters.resolves.Load(), counters.transports.Load(), counters.graphQL.Load())
	}
	first, _ := s.readContext(ctx, request)

	now = now.Add(readContextTTL + time.Second)
	if _, code := s.Read(ctx, "github.pr.detail", request); code != "" {
		t.Fatal(code)
	}
	if counters.resolves.Load() != 2 || counters.transports.Load() != 2 {
		t.Fatalf("expired context was reused: resolves=%d transports=%d", counters.resolves.Load(), counters.transports.Load())
	}
	first.w.mu.Lock()
	closes := first.w.closes
	first.w.mu.Unlock()
	if closes == 0 {
		t.Fatal("expired transport kept its idle connections")
	}
}

// A viewer follows a changed remote by asking for the repository right after the change.
func TestRepositoryReadSeesAChangedRemoteAtOnce(t *testing.T) {
	t.Parallel()
	s, binding, counters := readFixture(t)
	ctx := context.Background()
	repository := ReadRequest{Root: binding.Root, Repository: binding.Repository}
	detail := repository
	detail.Number = 7
	if _, code := s.Read(ctx, "github.pr.detail", detail); code != "" {
		t.Fatal(code)
	}

	readGit(t, binding.Root, "remote", "set-url", "origin", "https://github.com/test/moved.git")
	for _, read := range []struct {
		method  string
		request ReadRequest
	}{{"github.pr.repository", repository}, {"github.pr.detail", detail}} {
		result, code := s.Read(ctx, read.method, read.request)
		if code != "" || result.Repository.NameWithOwner != "test/moved" {
			t.Fatalf("%s read %q, code %q", read.method, result.Repository.NameWithOwner, code)
		}
	}
	if counters.resolves.Load() != 1 || counters.transports.Load() != 1 {
		t.Fatalf("the change dropped the shared login: resolves=%d transports=%d",
			counters.resolves.Load(), counters.transports.Load())
	}
}

func TestCancelledReadKeepsTheSharedContext(t *testing.T) {
	t.Parallel()
	s, binding, counters := readFixture(t)
	ctx := context.Background()
	request := ReadRequest{Root: binding.Root, Repository: binding.Repository, Number: 7}
	if _, code := s.Read(ctx, "github.pr.detail", request); code != "" {
		t.Fatal(code)
	}

	cancelled, cancel := context.WithCancel(ctx)
	cancel()
	if _, code := s.currentContext(cancelled, request); code == "" {
		t.Fatal("a cancelled read found the remotes")
	}
	if _, code := s.Read(ctx, "github.pr.detail", request); code != "" {
		t.Fatal(code)
	}
	if counters.resolves.Load() != 1 || counters.transports.Load() != 1 {
		t.Fatalf("a cancelled read dropped the shared login: resolves=%d transports=%d",
			counters.resolves.Load(), counters.transports.Load())
	}
}

func TestReadContextIsEvictedWhenAuthenticationFailsAndOnClose(t *testing.T) {
	t.Parallel()
	s, binding, counters := readFixture(t)
	ctx := context.Background()
	request := ReadRequest{Root: binding.Root, Repository: binding.Repository, Number: 7}
	if _, code := s.Read(ctx, "github.pr.detail", request); code != "" {
		t.Fatal(code)
	}
	stale, _ := s.readContext(ctx, request)

	counters.status.Store(401)
	if _, code := s.Read(ctx, "github.pr.detail", request); code != "authenticationRequired" {
		t.Fatalf("code = %q", code)
	}
	counters.status.Store(200)
	if _, code := s.Read(ctx, "github.pr.detail", request); code != "" {
		t.Fatal(code)
	}
	if counters.resolves.Load() != 2 || counters.transports.Load() != 2 {
		t.Fatalf("rejected credentials were kept: resolves=%d transports=%d", counters.resolves.Load(), counters.transports.Load())
	}
	stale.w.mu.Lock()
	closes := stale.w.closes
	stale.w.mu.Unlock()
	if closes == 0 {
		t.Fatal("evicted transport kept its idle connections")
	}

	live, _ := s.readContext(ctx, request)
	s.Close()
	live.w.mu.Lock()
	closes = live.w.closes
	live.w.mu.Unlock()
	if closes == 0 || len(s.reads.entries) != 0 {
		t.Fatalf("Close left a context: closes=%d entries=%d", closes, len(s.reads.entries))
	}
}

func TestReadWithoutGHOrTokenReportsMissingExecutable(t *testing.T) {
	t.Parallel()
	s, binding, _ := readFixture(t)
	git, err := exec.LookPath("git")
	if err != nil {
		t.Skip("git is not installed")
	}
	bin := t.TempDir()
	if err := os.Symlink(git, filepath.Join(bin, "git")); err != nil {
		t.Fatal(err)
	}
	s.resolve = func(context.Context, string, map[string]string) (map[string]string, error) {
		return map[string]string{"PATH": bin}, nil
	}
	request := ReadRequest{Root: binding.Root, Repository: binding.Repository, Number: 7}
	if _, code := s.Read(context.Background(), "github.pr.detail", request); code != "credentialExecutableMissing" {
		t.Fatalf("code = %q", code)
	}
}

func TestReadContextsDoNotCrossCheckoutsAndAreBounded(t *testing.T) {
	t.Parallel()
	s, binding, counters := readFixture(t)
	ctx := context.Background()
	for i := range maximumReadContexts + 4 {
		// Distinct keys; the binding check is bypassed by loading the cache directly.
		request := ReadRequest{Root: binding.Root, Repository: binding.Repository + string(rune('a'+i))}
		s.reads.mu.Lock()
		s.reads.evictLocked()
		ready := make(chan struct{})
		close(ready)
		s.reads.entries[readKey(request)] = &readContext{w: &workflow{}, ready: ready, expires: time.Now().Add(time.Minute)}
		s.reads.mu.Unlock()
	}
	if len(s.reads.entries) > maximumReadContexts {
		t.Fatalf("cache holds %d contexts", len(s.reads.entries))
	}
	request := ReadRequest{Root: binding.Root, Repository: binding.Repository, Number: 7}
	if _, code := s.Read(ctx, "github.pr.detail", request); code != "" || counters.resolves.Load() != 1 {
		t.Fatalf("code=%q resolves=%d", code, counters.resolves.Load())
	}
}

func TestMergeAuthorityReadsRulesAlongsideTheHintedBase(t *testing.T) {
	t.Parallel()
	s, binding, counters := readFixture(t)
	ctx := context.Background()
	request := ReadRequest{Root: binding.Root, Repository: binding.Repository, Number: 7, BaseRef: "main"}
	result, code := s.Read(ctx, "github.pr.mergeAuthority", request)
	if code != "" || len(result.Rules) == 0 || counters.rules.Load() != 1 || counters.graphQL.Load() != 1 {
		t.Fatalf("hint matched: %q rules=%d graphql=%d", code, counters.rules.Load(), counters.graphQL.Load())
	}

	counters.baseRef.Store("release")
	if result, code = s.Read(ctx, "github.pr.mergeAuthority", request); code != "" || len(result.Rules) == 0 {
		t.Fatalf("stale hint: %q", code)
	}
	if counters.rules.Load() != 3 {
		t.Fatalf("a stale hint must be followed by the actual base's rules, got %d rule reads", counters.rules.Load())
	}

	bad := request
	bad.BaseRef = "refs/../x"
	if _, code = s.Read(ctx, "github.pr.mergeAuthority", bad); code != "invalid_request" {
		t.Fatalf("invalid hint: %q", code)
	}
	detail := request
	if _, code = s.Read(ctx, "github.pr.detail", detail); code != "invalid_request" {
		t.Fatalf("hint on another method: %q", code)
	}
}

func TestBeginReadsAndMutationsShareOneOwnerEnvironment(t *testing.T) {
	t.Parallel()
	s, binding, counters := readFixture(t)
	now := time.Now()
	s.reads.now = func() time.Time { return now }
	s.network.now = func() time.Time { return now }
	ctx := context.Background()
	begin := remotegit.Request{Method: "github.begin", Repository: binding.Repository, Root: binding.Root, TimeoutMS: 5000}
	for range 2 {
		if result := s.Execute(ctx, begin, nil, func(remotegit.Event) error { return nil }); result.Context == "" {
			t.Fatal(result)
		}
	}
	if _, code := s.Read(ctx, "github.pr.detail", ReadRequest{Root: binding.Root, Repository: binding.Repository, Number: 7}); code != "" {
		t.Fatal(code)
	}
	checkout, code := s.OpenMutationCheckout(ctx, binding.Repository, binding.Root)
	if code != "" {
		t.Fatal(code)
	}
	if _, err := s.NetworkEnvironment(ctx, binding.Root); err != nil {
		t.Fatal(err)
	}
	if counters.resolves.Load() != 1 {
		t.Fatalf("environment captured %d times within the TTL", counters.resolves.Load())
	}
	if checkout.Base.NameWithOwner != "test/base" || checkout.work.environment["GH_TOKEN"] != "synthetic" {
		t.Fatalf("checkout lost the shared context: %+v", checkout.Base)
	}

	// Begin gets its own copy, so one workflow cannot change another's environment.
	first, _ := s.network.get(ctx, binding.Root)
	first["GH_TOKEN"] = "changed"
	if second, _ := s.network.get(ctx, binding.Root); second["GH_TOKEN"] != "synthetic" {
		t.Fatal("callers share one map")
	}

	now = now.Add(networkEnvironmentTTL + time.Second)
	if result := s.Execute(ctx, begin, nil, func(remotegit.Event) error { return nil }); result.Context == "" {
		t.Fatal(result)
	}
	if counters.resolves.Load() != 2 {
		t.Fatalf("expired environment was reused: %d captures", counters.resolves.Load())
	}
}

func TestRejectedCredentialsDropTheSharedEnvironmentForMutationsAndBegin(t *testing.T) {
	t.Parallel()
	s, binding, counters := readFixture(t)
	ctx := context.Background()
	checkout, code := s.OpenMutationCheckout(ctx, binding.Repository, binding.Root)
	if code != "" {
		t.Fatal(code)
	}
	counters.status.Store(401)
	if _, code := checkout.PullRequest(ctx, 7); code != "authenticationRequired" {
		t.Fatalf("code = %q", code)
	}
	counters.status.Store(200)
	begin := remotegit.Request{Method: "github.begin", Repository: binding.Repository, Root: binding.Root, TimeoutMS: 5000}
	if result := s.Execute(ctx, begin, nil, func(remotegit.Event) error { return nil }); result.Context == "" {
		t.Fatal(result)
	}
	if counters.resolves.Load() != 2 {
		t.Fatalf("rejected credentials stayed cached: %d captures", counters.resolves.Load())
	}
	again, code := s.OpenMutationCheckout(ctx, binding.Repository, binding.Root)
	if code != "" || again.work == checkout.work || counters.resolves.Load() != 2 {
		t.Fatalf("code=%q captures=%d", code, counters.resolves.Load())
	}
}
