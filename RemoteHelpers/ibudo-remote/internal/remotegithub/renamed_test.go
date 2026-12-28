package remotegithub

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"sync/atomic"
	"testing"

	"ibudo-remote/internal/remotegit"
)

// renamedFixture is a checkout whose remotes still have the names from before a rename. Like
// GitHub, GraphQL answers to both names with the new one and REST redirects the old one, until
// taken is set: then other repositories have the old names.
func renamedFixture(t *testing.T) (s *Service, binding remotegit.Request, requests *atomic.Int32, taken *atomic.Bool) {
	t.Helper()
	s, binding = fixture(t)
	readGit(t, binding.Root, "remote", "add", "origin", "https://github.com/test/former-fork.git")
	readGit(t, binding.Root, "remote", "add", "upstream", "https://github.com/test/former.git")
	s.resolve = func(context.Context, string, map[string]string) (map[string]string, error) {
		return map[string]string{"PATH": "/usr/bin:/bin", "GH_TOKEN": "synthetic"}, nil
	}
	requests, taken = &atomic.Int32{}, &atomic.Bool{}
	s.transport = func(map[string]string, string) (*http.Transport, error) {
		transport := &http.Transport{}
		transport.RegisterProtocol("https", recordingGitHub(func(r *http.Request) (*http.Response, error) {
			requests.Add(1)
			status, body := 200, `[]`
			if strings.HasSuffix(r.URL.Path, "/graphql") {
				var query struct {
					Variables struct{ Owner, Name string }
				}
				if err := json.NewDecoder(r.Body).Decode(&query); err != nil {
					return nil, err
				}
				name := query.Variables.Owner + "/" + query.Variables.Name
				if !taken.Load() {
					name = strings.Replace(name, "former", "Current", 1)
				}
				body = `{"data":{"repository":{"nameWithOwner":"` + name + `","pullRequest":{"number":7,"baseRefName":"main"}}}}`
			} else if strings.Contains(r.URL.Path, "former") {
				status, body = 301, ``
			}
			return &http.Response{StatusCode: status, Header: http.Header{"Location": {"https://api.github.com/repositories/1"}}, Body: io.NopCloser(strings.NewReader(body))}, nil
		}))
		return transport, nil
	}
	return s, binding, requests, taken
}

func TestReadsUseTheNameGitHubAnswersWith(t *testing.T) {
	t.Parallel()
	s, binding, requests, _ := renamedFixture(t)
	ctx := context.Background()
	oid := strings.Repeat("a", 40)
	for _, read := range []struct {
		method  string
		request ReadRequest
	}{
		{"repository", ReadRequest{}},
		{"detail", ReadRequest{Number: 7}},
		{"mergeAuthority", ReadRequest{Number: 7, BaseRef: "main"}},
		{"checksBatch", ReadRequest{Numbers: []int32{7}}},
		{"commitAvatars", ReadRequest{Commits: []string{oid}}},
		{"head", ReadRequest{Remote: "origin", FullRef: "refs/heads/topic"}},
	} {
		read.request.Root, read.request.Repository = binding.Root, binding.Repository
		result, code := s.Read(ctx, "github.pr."+read.method, read.request)
		if code != "" || result.Repository.NameWithOwner != "test/current" {
			t.Fatalf("%s read %q, code %q", read.method, result.Repository.NameWithOwner, code)
		}
		if read.method == "head" && result.HeadRepository.NameWithOwner != "test/current-fork" {
			t.Fatalf("head read %q", result.HeadRepository.NameWithOwner)
		}
	}
	if requests.Load() != 7 {
		t.Fatalf("a renamed repository cost extra requests: %d", requests.Load())
	}
	// A viewer reads the remotes itself, so it needs both names.
	result, _ := s.Read(ctx, "github.pr.repository", ReadRequest{Root: binding.Root, Repository: binding.Repository})
	renamed := map[string]string{}
	for _, repository := range result.Renamed {
		renamed[repository.From.NameWithOwner] = repository.To.NameWithOwner
	}
	if len(renamed) != 2 || renamed["test/former"] != "test/current" || renamed["test/former-fork"] != "test/current-fork" {
		t.Fatalf("renamed = %v", renamed)
	}
}

func TestMutationsAskGitHubWhenTheRemoteHasAnotherName(t *testing.T) {
	t.Parallel()
	s, binding, requests, taken := renamedFixture(t)
	ctx := context.Background()
	checkout, code := s.OpenMutationCheckout(ctx, binding.Repository, binding.Root)
	if code != "" {
		t.Fatal(code)
	}
	if !checkout.BelongsTo(ctx, "github.com", "test/current") || checkout.Base.NameWithOwner != "test/current" {
		t.Fatalf("base = %+v", checkout.Base)
	}
	if !checkout.RemoteIs(ctx, "origin", "test/current-fork") || !checkout.PushRemoteMatches(ctx, "origin") {
		t.Fatalf("origin = %+v", checkout.Remote("origin"))
	}
	if requests.Load() != 2 {
		t.Fatalf("asked %d times", requests.Load())
	}
	if checkout.BelongsTo(ctx, "github.com", "test/another") || checkout.RemoteIs(ctx, "missing", "test/current") {
		t.Fatal("another repository was accepted")
	}
	readGit(t, binding.Root, "remote", "set-url", "--push", "upstream", "https://github.com/test/former-fork.git")
	if checkout.PushRemoteMatches(ctx, "upstream") {
		t.Fatal("a push address of another repository was accepted")
	}

	// A push still goes to the old name, so the answers from before do not count any more.
	taken.Store(true)
	readGit(t, binding.Root, "remote", "set-url", "origin", "https://github.com/test/current-fork.git")
	readGit(t, binding.Root, "remote", "set-url", "--push", "origin", "https://github.com/test/former-fork.git")
	s.reads.closeAll()
	checkout, code = s.OpenMutationCheckout(ctx, binding.Repository, binding.Root)
	if code != "" {
		t.Fatal(code)
	}
	if checkout.BelongsTo(ctx, "github.com", "test/current") || checkout.RemoteIs(ctx, "upstream", "test/current") {
		t.Fatal("a repository that took the old name was accepted")
	}
	if !checkout.RemoteIs(ctx, "origin", "test/current-fork") || checkout.PushRemoteMatches(ctx, "origin") {
		t.Fatal("a push to a repository that took the old name was accepted")
	}
}
