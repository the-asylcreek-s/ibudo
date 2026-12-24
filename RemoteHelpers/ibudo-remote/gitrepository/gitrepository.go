// Package gitrepository exposes the validated Git implementation to the host server.
package gitrepository

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"runtime"
	"strings"

	"ibudo-remote/internal/remotegit"
	"ibudo-remote/internal/remotegithub"
	"ibudo-remote/toolpath"
)

type Request = remotegit.Request
type Result = remotegit.Result
type Event = remotegit.Event
type Repository = remotegit.Repository

const MaximumInputBytes = remotegit.MaximumInputBytes
const ChunkBytes = remotegit.ChunkBytes
const MaximumBindings = remotegit.MaximumBindings

type Service struct {
	git    *remotegit.Service
	github *remotegithub.Service
}

func New() *Service {
	git := remotegit.New()
	git.RestrictReadCommands = runtime.GOOS == "darwin"
	github := remotegithub.NewWithBaseline(git, remotegithub.LaunchdBaseline)
	git.NetworkEnvironment = github.NetworkEnvironment
	return &Service{git: git, github: github}
}

// NewWithOwnerGitHubRuntime supplies the environment and transport for an embedded owner service.
func NewWithOwnerGitHubRuntime(environment func(context.Context, string) (map[string]string, error), transport func(map[string]string, string) (*http.Transport, error)) *Service {
	s := New()
	s.github = remotegithub.NewWithOwnerRuntime(s.git, environment, transport)
	s.git.NetworkEnvironment = s.github.NetworkEnvironment
	return s
}

// SetToolsForTesting replaces the resolver that finds git.
func (s *Service) SetToolsForTesting(tools *toolpath.Resolver) { s.git.Tools = tools }

func (s *Service) Close()                                  { s.github.Close() }
func (s *Service) ValidateBinding(token, root string) bool { return s.git.ValidateBinding(token, root) }
func (s *Service) Execute(ctx context.Context, request Request, input *os.File, emit func(Event) error) Result {
	if strings.HasPrefix(request.Method, "github.") {
		return s.github.Execute(ctx, request, input, emit)
	}
	if request.GitHubContext != "" {
		return s.github.Git(ctx, request, input, emit)
	}
	return s.git.Execute(ctx, request, input, emit)
}

type GitHubReadResult = remotegithub.ReadResult

func (s *Service) ReadGitHub(ctx context.Context, method string, payload json.RawMessage) (GitHubReadResult, string) {
	var request remotegithub.ReadRequest
	if err := remotegit.Decode(payload, &request); err != nil {
		return GitHubReadResult{}, "invalid_request"
	}
	return s.github.Read(ctx, method, request)
}

type GitHubMutationCheckout = remotegithub.MutationCheckout
type GitHubMutationPR = remotegithub.MutationPR
type GitHubMutationRefusal = remotegithub.MutationRefusal
type GitHubMutationMergeSnapshot = remotegithub.MutationMergeSnapshot
type GitHubMutationMergeAuthority = remotegithub.MutationMergeAuthority

const GitHubMutationInputLimit = remotegithub.MutationInputLimit

func (s *Service) ValidateCheckoutBinding(ctx context.Context, token, root string) bool {
	return s.git.ValidateCheckoutBinding(ctx, token, root)
}

func (s *Service) OpenGitHubMutationCheckout(ctx context.Context, token, root string) (*GitHubMutationCheckout, string) {
	return s.github.OpenMutationCheckout(ctx, token, root)
}
