package remotegithub

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"ibudo-remote/internal/remotegit"
)

type recordingGitHub func(*http.Request) (*http.Response, error)

func (record recordingGitHub) RoundTrip(r *http.Request) (*http.Response, error) {
	return record(r)
}

func readGit(t *testing.T, root string, args ...string) {
	t.Helper()
	if output, err := exec.Command("git", append([]string{"-C", root}, args...)...).CombinedOutput(); err != nil {
		t.Fatalf("fixture git %v: %v: %s", args, err, output)
	}
}

func TestTypedGitHubUsesBoundCheckoutAndOwnerDirectoryHook(t *testing.T) {
	t.Parallel()
	s, binding := fixture(t)
	root := binding.Root
	readGit(t, root, "remote", "add", "origin", "https://github.com/test/fork.git")
	readGit(t, root, "remote", "add", "upstream", "https://github.com/test/base.git")
	zsh, err := exec.LookPath("zsh")
	if err != nil {
		t.Skip("zsh unavailable")
	}
	home := t.TempDir()
	// A stand-in for direnv: its zsh hook exports the directory's .env.auth from precmd,
	// the way the owner's direnv setup does, without requiring direnv on the machine.
	direnv := filepath.Join(home, "direnv")
	for path, source := range map[string]string{
		direnv: "#!/bin/sh\ncat <<'HOOK'\n" +
			"_fixture_direnv() { [ -f \"$PWD/.env.auth\" ] && export \"$(cat \"$PWD/.env.auth\")\"; }\n" +
			"typeset -ag precmd_functions; precmd_functions+=(_fixture_direnv)\nHOOK\n",
		filepath.Join(home, ".zshrc"):    "eval \"$(\"$IBUDO_FIXTURE_DIRENV\" hook zsh)\"\n",
		filepath.Join(root, ".env.auth"): "GH_TOKEN=owner-directory-token\n",
	} {
		if err := os.WriteFile(path, []byte(source), 0700); err != nil {
			t.Fatal(err)
		}
	}
	baseline := map[string]string{
		"HOME": home, "ZDOTDIR": home, "PATH": "/usr/bin:/bin", "IBUDO_FIXTURE_DIRENV": direnv,
		"GITHUB_TOKEN": "wrong-token",
	}
	s.resolve = func(ctx context.Context, cwd string, _ map[string]string) (map[string]string, error) {
		return captureEnvironment(ctx, cwd, zsh, home, baseline)
	}
	calls := 0
	s.transport = func(map[string]string, string) (*http.Transport, error) {
		transport := &http.Transport{}
		transport.RegisterProtocol("https", recordingGitHub(func(r *http.Request) (*http.Response, error) {
			calls++
			if r.Method == "PATCH" && r.URL.String() == "https://api.github.com/repos/test/base/pulls/12" {
				var input struct{ State string }
				if r.Header.Get("Authorization") != "Bearer owner-directory-token" ||
					json.NewDecoder(r.Body).Decode(&input) != nil || input.State != "closed" {
					t.Error("close request did not use the owner directory token and typed payload")
				}
				return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{"number":12,"state":"closed"}`))}, nil
			}
			if r.URL.String() != "https://api.github.com/graphql" || r.Method != "POST" ||
				r.Header.Get("Authorization") != "Bearer owner-directory-token" {
				t.Error("unexpected destination, verb, or owner authentication")
			}
			var input struct {
				Query     string
				Variables struct {
					Owner, Name string
					States      []string
				}
			}
			if json.NewDecoder(r.Body).Decode(&input) != nil || !strings.HasPrefix(input.Query, "query(") ||
				!strings.Contains(input.Query, "pullRequests") || input.Variables.Owner != "test" ||
				input.Variables.Name != "base" || strings.Join(input.Variables.States, ",") != "CLOSED,MERGED" {
				t.Error("unexpected read document or variables")
			}
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{"data":{"repository":{"nameWithOwner":"test/base","pullRequests":{"nodes":[]}}}}`))}, nil
		}))
		return transport, nil
	}

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	request := ReadRequest{Root: root, Repository: binding.Repository, Filter: "closed", Selection: "repository"}
	if reply, code := s.Read(ctx, "github.pr.list", request); code != "" || reply.Repository.NameWithOwner != "test/base" || calls != 1 {
		t.Fatalf("list: %+v %q, calls=%d", reply, code, calls)
	}
	checkout, code := s.OpenMutationCheckout(ctx, binding.Repository, root)
	if code != "" {
		t.Fatal(code)
	}
	if ok, refusal := checkout.Close(ctx, 12); !ok || refusal != "" || calls != 2 {
		t.Fatalf("close: ok=%t refusal=%q calls=%d", ok, refusal, calls)
	}
}

func TestReadPRQueriesUseOwnerRemotesAndRedactFailures(t *testing.T) {
	t.Parallel()
	s, binding := fixture(t)
	root := binding.Root
	readGit(t, root, "remote", "add", "origin", "https://git.example.test/team/fork.git")
	readGit(t, root, "remote", "add", "upstream", "https://git.example.test/team/base.git")
	readGit(t, root, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "core.hooksPath=/dev/null", "commit", "--allow-empty", "--no-gpg-sign", "-m", "fixture")
	readGit(t, root, "branch", "-M", "local")
	readGit(t, root, "update-ref", "refs/remotes/origin/topic", "HEAD")
	readGit(t, root, "branch", "--set-upstream-to=origin/topic")

	resolved := 0
	token, path := "owner-enterprise-token", "/usr/bin:/bin"
	s.resolve = func(context.Context, string, map[string]string) (map[string]string, error) {
		resolved++
		return map[string]string{"PATH": path, "GH_HOST": "git.example.test", "GH_ENTERPRISE_TOKEN": token}, nil
	}
	type exchange struct {
		path, document string
		variables      map[string]any
		status         int
		body           string
	}
	var exchanges []exchange
	calls := 0
	s.transport = func(map[string]string, string) (*http.Transport, error) {
		transport := &http.Transport{}
		transport.RegisterProtocol("https", recordingGitHub(func(r *http.Request) (*http.Response, error) {
			calls++
			if len(exchanges) == 0 {
				t.Fatal("unexpected GitHub outbound request")
			}
			next := exchanges[0]
			exchanges = exchanges[1:]
			if r.URL.String() != "https://git.example.test"+next.path || r.Header.Get("Authorization") != "Bearer owner-enterprise-token" {
				t.Error("unexpected destination or authentication")
			}
			if next.document == "" {
				if r.Method != "GET" {
					t.Error("expected GET")
				}
			} else {
				var input struct {
					Query     string
					Variables map[string]any
				}
				if r.Method != "POST" || json.NewDecoder(r.Body).Decode(&input) != nil ||
					!strings.HasPrefix(input.Query, "query(") || !strings.Contains(input.Query, next.document) {
					t.Error("unexpected GraphQL read")
				}
				for key, want := range next.variables {
					if input.Variables[key] != want {
						t.Errorf("unexpected variable %s", key)
					}
				}
			}
			return &http.Response{StatusCode: next.status, Header: http.Header{"X-Github-Request-Id": {"secret-header"}}, Body: io.NopCloser(strings.NewReader(next.body))}, nil
		}))
		return transport, nil
	}
	ctx := context.Background()
	request := ReadRequest{Root: root, Repository: binding.Repository}
	if result, code := s.Read(ctx, "github.pr.list", ReadRequest{Root: root + "/else", Repository: request.Repository, Filter: "open", Selection: "repository"}); code != "invalid_repository" || resolved != 0 || calls != 0 {
		t.Fatalf("invalid root: %+v %q, resolves=%d, calls=%d", result, code, resolved, calls)
	}
	spoof := request
	spoof.Remote, spoof.FullRef = "https://evil.example/team/fork", "refs/heads/topic"
	if _, code := s.Read(ctx, "github.pr.head", spoof); code != "repositoryUnresolved" || calls != 0 {
		t.Fatalf("spoofed remote: %q, calls=%d", code, calls)
	}
	for _, test := range []struct {
		method, suffix, want string
		input                ReadRequest
		exchanges            []exchange
	}{
		{"repository", "", "defaultBranchRef", request, []exchange{
			{"/api/graphql", "viewerDefaultMergeMethod", map[string]any{"owner": "team", "name": "base"}, 200, `{"data":{"viewer":{"login":"owner"},"repository":{"nameWithOwner":"team/base","defaultBranchRef":{"name":"main"}}}}`},
		}},
		{"list", "for branch", "pullRequests", ReadRequest{Root: root, Repository: binding.Repository, Filter: "open", Selection: "currentBranch"}, []exchange{
			{"/api/graphql", "headRefName:$head", map[string]any{"head": "topic", "name": "base"}, 200, `{"data":{"repository":{"nameWithOwner":"team/base","pullRequests":{"nodes":[]}}}}`},
		}},
		{"current", "", `"number":7`, request, []exchange{
			{"/api/graphql", "associatedPullRequests", map[string]any{"name": "fork", "qualifiedName": "refs/heads/topic"}, 200, `{"data":{"repository":{"nameWithOwner":"team/fork","ref":{"target":{"oid":"1234567890123456789012345678901234567890"},"associatedPullRequests":{"nodes":[{"number":2,"repository":{"nameWithOwner":"other/base"}},{"number":3,"repository":{"nameWithOwner":"team/base"},"headRepository":{"nameWithOwner":"other/fork"},"headRefName":"topic","headRefOid":"1234567890123456789012345678901234567890","state":"OPEN"},{"number":7,"repository":{"nameWithOwner":"team/base"},"headRepository":{"nameWithOwner":"team/fork"},"headRefName":"topic","headRefOid":"1234567890123456789012345678901234567890","state":"OPEN"}]}}}}}`},
		}},
		{"detail", "", "number", ReadRequest{Root: root, Repository: binding.Repository, Number: 7}, []exchange{
			{"/api/graphql", "pullRequest(number:$number)", map[string]any{"name": "base", "number": float64(7)}, 200, `{"data":{"repository":{"nameWithOwner":"team/base","pullRequest":{"number":7}}}}`},
		}},
		{"checks", "", "endCursor", ReadRequest{Root: root, Repository: binding.Repository, Number: 7, Cursor: "opaque cursor"}, []exchange{
			{"/api/graphql", "statusCheckRollup", map[string]any{"cursor": "opaque cursor"}, 200, `{"data":{"repository":{"nameWithOwner":"team/base","pullRequest":{"headRefOid":"1234567890123456789012345678901234567890","statusCheckRollup":{"contexts":{"pageInfo":{"endCursor":null}}}}}}}`},
		}},
		{"head", "", "Organization", ReadRequest{Root: root, Repository: binding.Repository, Remote: "origin", FullRef: "refs/heads/topic"}, []exchange{
			{"/api/graphql", "ref(qualifiedName:$qualifiedName)", map[string]any{"name": "fork", "qualifiedName": "refs/heads/topic"}, 200, `{"data":{"repository":{"nameWithOwner":"team/fork","owner":{"__typename":"Organization","login":"team"},"ref":null}}}`},
		}},
		{"createMetadata", "", "labels", ReadRequest{Root: root, Repository: binding.Repository, Field: "label", Query: "query-text"}, []exchange{
			{"/api/graphql", "labels(first:20,query:$query", map[string]any{"query": "query-text"}, 200, `{"data":{"repository":{"nameWithOwner":"team/base","labels":{"nodes":[]}}}}`},
		}},
		{"mergeAuthority", "", "mergeQueue", ReadRequest{Root: root, Repository: binding.Repository, Number: 7}, []exchange{
			{"/api/graphql", "viewerCanEnableAutoMerge", map[string]any{"number": float64(7)}, 200, `{"data":{"repository":{"nameWithOwner":"team/base","pullRequest":{"baseRefName":"release/stable","mergeQueue":null}}}}`},
			{"/api/v3/repos/team/base/rules/branches/release%2Fstable?per_page=100", "", nil, 200, `[{"type":"required_linear_history"}]`},
		}},
	} {
		t.Run(test.method+test.suffix, func(t *testing.T) {
			exchanges = test.exchanges
			result, code := s.Read(ctx, "github.pr."+test.method, test.input)
			if code != "" || len(exchanges) != 0 || !strings.Contains(string(result.Data), test.want) {
				t.Fatalf("read: %+v %q, remaining calls=%d", result, code, len(exchanges))
			}
		})
	}

	t.Run("renamed repository", func(t *testing.T) {
		exchanges = []exchange{{"/api/graphql", "viewerDefaultMergeMethod", map[string]any{"name": "base"}, 200,
			`{"data":{"repository":{"nameWithOwner":"team/renamed","defaultBranchRef":{"name":"main"}}}}`}}
		if result, code := s.Read(ctx, "github.pr.repository", request); code != "repositoryUnresolved" || result.Data != nil || len(exchanges) != 0 {
			t.Fatalf("renamed repository: %+v %q, remaining calls=%d", result, code, len(exchanges))
		}
	})

	t.Run("list uses branch from non-GitHub upstream", func(t *testing.T) {
		readGit(t, root, "remote", "set-url", "origin", "https://git.example.invalid/team/mirror.git")
		t.Cleanup(func() {
			readGit(t, root, "remote", "set-url", "origin", "https://git.example.test/team/fork.git")
		})
		exchanges = []exchange{{"/api/graphql", "headRefName:$head", map[string]any{"name": "base", "head": "topic"}, 200,
			`{"data":{"repository":{"nameWithOwner":"team/base","pullRequests":{"nodes":[]}}}}`}}
		list := request
		list.Filter, list.Selection = "open", "currentBranch"
		if result, code := s.Read(ctx, "github.pr.list", list); code != "" || result.HeadRef != "refs/heads/topic" || result.HeadRepository != nil || len(exchanges) != 0 {
			t.Fatalf("list with mirror upstream: %+v %q, remaining calls=%d", result, code, len(exchanges))
		}
		before := calls
		if _, code := s.Read(ctx, "github.pr.current", request); code != "repositoryUnresolved" || calls != before {
			t.Fatalf("current with mirror upstream: %q, outbound=%d", code, calls-before)
		}
	})

	request.Number = 7
	for _, failure := range []struct {
		status     int
		body, code string
	}{
		{401, "owner-enterprise-token secret-response", "authenticationRequired"},
		{422, "owner-enterprise-token secret-response", "http_status"},
		{200, `{"errors":[{"message":"owner-enterprise-token secret-response"}],"data":{"secret":"secret-response"}}`, "malformedOutput"},
		{200, strings.Repeat("secret-response", 512*1024), "responseTooLarge"},
	} {
		exchanges = []exchange{{"/api/graphql", "pullRequest", nil, failure.status, failure.body}}
		result, code := s.Read(ctx, "github.pr.detail", request)
		encoded, _ := json.Marshal(result)
		if code != failure.code || len(exchanges) != 0 ||
			strings.Contains(string(encoded)+code, "secret") || strings.Contains(string(encoded)+code, token) {
			t.Fatalf("failure leaked or changed: code=%q, remaining calls=%d", code, len(exchanges))
		}
	}
	// GitHub's Linux machines have gh in /usr/bin, so look in an empty folder instead.
	token, path = "", t.TempDir()
	// Reads share one environment for readContextTTL; a changed token shows once it lapses.
	s.reads.closeAll()
	s.network.clear()
	before := calls
	if _, code := s.Read(ctx, "github.pr.detail", request); code != "credentialExecutableMissing" || calls != before {
		t.Fatalf("missing owner token: %q, outbound=%d", code, calls-before)
	}
}

func TestReadRejectsStaleNestedCheckoutBinding(t *testing.T) {
	t.Parallel()
	s, parent := fixture(t)
	readGit(t, parent.Root, "remote", "add", "origin", "https://github.com/test/parent.git")
	nested := filepath.Join(parent.Root, "nested")
	readGit(t, parent.Root, "init", "--quiet", nested)
	ctx := context.Background()
	discovered := s.git.Execute(ctx, remotegit.Request{Method: "git.discover", CWD: nested}, nil, nil)
	if len(discovered.Repositories) != 1 || discovered.Repositories[0].Root != nested {
		t.Fatalf("discover nested checkout: %+v", discovered)
	}
	if err := os.Rename(filepath.Join(nested, ".git"), filepath.Join(nested, "old-git")); err != nil {
		t.Fatal(err)
	}
	resolves, calls := 0, 0
	s.resolve = func(context.Context, string, map[string]string) (map[string]string, error) {
		resolves++
		return map[string]string{"PATH": "/usr/bin:/bin", "GH_TOKEN": "nested-owner-token"}, nil
	}
	s.transport = func(map[string]string, string) (*http.Transport, error) {
		transport := &http.Transport{}
		transport.RegisterProtocol("https", recordingGitHub(func(*http.Request) (*http.Response, error) {
			calls++
			return nil, errors.New("unexpected outbound request")
		}))
		return transport, nil
	}
	request := ReadRequest{Root: nested, Repository: discovered.Repositories[0].Token}
	if _, code := s.Read(ctx, "github.pr.repository", request); code != "invalid_repository" || resolves != 0 || calls != 0 {
		t.Fatalf("stale binding: %q, resolves=%d, outbound=%d", code, resolves, calls)
	}
}
