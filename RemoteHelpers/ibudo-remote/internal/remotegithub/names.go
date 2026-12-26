package remotegithub

import (
	"context"
	"strings"

	"ibudo-remote/internal/remotegit"
)

// A remote can keep the name its repository had before a rename or a move. Git and GraphQL still
// accept that name, and GraphQL answers with the one the repository has now. REST redirects it.

type RenamedRepository struct {
	From remotegit.GitHubRepository `json:"from"`
	To   remotegit.GitHubRepository `json:"to"`
}

// answered remembers the name GitHub gave repo, or reports false when it gave none.
func (s *Service) answered(repo remotegit.GitHubRepository, name string) bool {
	if name == "" {
		return false
	}
	s.names.Store(repo, remotegit.GitHubRepository{Host: repo.Host, NameWithOwner: strings.ToLower(name)})
	return true
}

// current returns repo under the name GitHub last answered with.
func (s *Service) current(repo remotegit.GitHubRepository) remotegit.GitHubRepository {
	if answer, ok := s.names.Load(repo); ok {
		return answer.(remotegit.GitHubRepository)
	}
	return repo
}

// currentUnless returns repo under its current name, and asks GitHub for that name unless it is
// already the expected one.
func (s *Service) currentUnless(ctx context.Context, w *workflow, repo remotegit.GitHubRepository, expected string) remotegit.GitHubRepository {
	if current := s.current(repo); strings.EqualFold(current.NameWithOwner, expected) {
		return current
	}
	var ignored struct{}
	_ = s.graphQLRead(ctx, w, repo, "", "", "", nil, &ignored)
	return s.current(repo)
}

func (s *Service) useCurrentNames(shared *readContext, result *ReadResult) {
	result.Repository = s.current(result.Repository)
	if result.HeadRepository != nil {
		head := s.current(*result.HeadRepository)
		result.HeadRepository = &head
	}
	for _, remote := range shared.remotes {
		if current := s.current(remote); current != remote {
			result.Renamed = append(result.Renamed, RenamedRepository{remote, current})
		}
	}
}
