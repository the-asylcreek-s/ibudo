// Package gitrepository exposes the validated Git implementation to the host server.
package gitrepository

import (
	"context"
	"encoding/json"
	"ibudo-remote/internal/remotegit"
	"ibudo-remote/internal/remotegithub"
	"os"
	"runtime"
	"strings"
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
	return &Service{git: git, github: remotegithub.NewWithBaseline(git, remotegithub.LaunchdBaseline)}
}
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
