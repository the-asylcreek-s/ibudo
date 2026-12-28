package remotegithub

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"reflect"
	"slices"
	"strings"
	"time"

	"ibudo-remote/internal/remotegit"
)

type ReadRequest struct {
	Root       string `json:"root"`
	Repository string `json:"repository"`
	Filter     string `json:"filter,omitempty"`
	Selection  string `json:"selection,omitempty"`
	Number     int32  `json:"number,omitempty"`
	Cursor     string `json:"cursor,omitempty"`
	Remote     string `json:"remote,omitempty"`
	FullRef    string `json:"fullRef,omitempty"`
	Field      string `json:"field,omitempty"`
	Query      string `json:"query,omitempty"`
	// BaseRef hints the pull request's base branch for github.pr.mergeAuthority, so the
	// branch rules are read alongside the pull request instead of after it.
	BaseRef string `json:"baseRef,omitempty"`
	// Numbers lists the pull requests of github.pr.checksBatch.
	Numbers []int32 `json:"numbers,omitempty"`
	// AvatarURL is the allowlisted avatar image URL for github.pr.avatar.
	AvatarURL string `json:"avatarUrl,omitempty"`
	// Commits lists the 40-char commit OIDs of github.pr.commitAvatars.
	Commits []string `json:"commits,omitempty"`
}

type ReadResult struct {
	Repository     remotegit.GitHubRepository  `json:"repository"`
	HeadRepository *remotegit.GitHubRepository `json:"headRepository,omitempty"`
	HeadRef        string                      `json:"headRef,omitempty"`
	Data           json.RawMessage             `json:"data"`
	Rules          json.RawMessage             `json:"rules,omitempty"`
	Renamed        []RenamedRepository         `json:"renamed,omitempty"`
}

const pullRequestFields = `
	number title state isDraft baseRefName headRefName headRefOid author { login avatarUrl(size:64) }
	headRepository { nameWithOwner url } isCrossRepository mergeable reviewDecision url updatedAt
	latestOpinionatedReviews(first:10) { nodes { state author { login } } }
`

// statusDetailFields is what github.pr.statusDetail reads beside one page of checks.
const statusDetailFields = `
	latestOpinionatedReviews(first:20) { nodes { state bodyText submittedAt author { login avatarUrl(size:64) } } }
	reviewRequests(first:20) { nodes { requestedReviewer {
		__typename
		... on User { login avatarUrl(size:64) }
		... on Bot { login }
		... on Mannequin { login }
		... on Team { name }
	} } }
	comments { totalCount }
`

const repositoryFields = `
	url defaultBranchRef { name } mergeCommitAllowed squashMergeAllowed
	rebaseMergeAllowed viewerDefaultMergeMethod
`

var listStates = map[string][]string{
	"open": {"OPEN"}, "closed": {"CLOSED", "MERGED"}, "merged": {"MERGED"}, "all": {"OPEN", "CLOSED", "MERGED"},
}

func (r ReadRequest) valid(method string) bool {
	numbers := r.Numbers
	r.Numbers = nil
	if method != "github.pr.checksBatch" && numbers != nil {
		return false
	}
	commits := r.Commits
	r.Commits = nil
	if method != "github.pr.commitAvatars" && commits != nil {
		return false
	}
	args := ReadRequest{Root: r.Root, Repository: r.Repository}
	switch method {
	case "github.pr.checksBatch":
		if !validChecksNumbers(numbers) {
			return false
		}
	case "github.pr.avatar":
		if r.AvatarURL == "" || len(r.AvatarURL) > 4096 {
			return false
		}
		args.AvatarURL = r.AvatarURL
	case "github.pr.commitAvatars":
		if !validCommitOIDs(commits) {
			return false
		}
	case "github.pr.repository":
	case "github.pr.list":
		if listStates[r.Filter] == nil || r.Selection != "repository" && r.Selection != "currentBranch" {
			return false
		}
		args.Filter, args.Selection = r.Filter, r.Selection
	case "github.pr.detail", "github.pr.mergeAuthority", "github.pr.checks", "github.pr.statusDetail":
		if r.Number <= 0 {
			return false
		}
		args.Number = r.Number
		if method == "github.pr.mergeAuthority" && r.BaseRef != "" {
			if !headRef("refs/heads/" + r.BaseRef) {
				return false
			}
			args.BaseRef = r.BaseRef
		}
		if method == "github.pr.checks" && len(r.Cursor) <= 4096 {
			args.Cursor = r.Cursor
		}
	case "github.pr.current":
	case "github.pr.head":
		if !headRef(r.FullRef) || len(r.Remote) > 256 {
			return false
		}
		args.FullRef, args.Remote = r.FullRef, r.Remote
	case "github.pr.createMetadata":
		if metadataFields[r.Field] == "" || len(r.Query) > 1024 {
			return false
		}
		args.Field, args.Query = r.Field, r.Query
	default:
		return false
	}
	return reflect.DeepEqual(args, r)
}

func (s *Service) Read(ctx context.Context, method string, request ReadRequest) (ReadResult, string) {
	if !request.valid(method) {
		return ReadResult{}, "invalid_request"
	}
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	if !s.git.ValidateCheckoutBinding(ctx, request.Repository, request.Root) {
		return ReadResult{}, readFailure(ctx, "invalid_repository")
	}
	load := s.readContext
	if method == "github.pr.repository" {
		load = s.currentContext
	}
	shared, code := load(ctx, request)
	if code != "" {
		return ReadResult{}, readFailure(ctx, code)
	}
	result := ReadResult{Repository: shared.base}
	if code = s.readPR(ctx, shared.w, method, request, shared.remotes, &result); code != "" {
		s.evictStale(ctx, request, shared, code)
		return ReadResult{}, readFailure(ctx, code)
	}
	s.useCurrentNames(shared, &result)
	return result, ""
}

func readFailure(ctx context.Context, code string) string {
	if ctx.Err() != nil {
		return contextFailure(ctx)
	}
	return code
}

func (s *Service) graphQLRead(ctx context.Context, w *workflow, repo remotegit.GitHubRepository, definitions, viewer, selection string, variables map[string]any, output any) string {
	if variables == nil {
		variables = map[string]any{}
	}
	variables["owner"], variables["name"], _ = strings.Cut(repo.NameWithOwner, "/")
	body, err := json.Marshal(map[string]any{
		"query":     "query($owner:String!,$name:String!" + definitions + "){" + viewer + " repository(owner:$owner,name:$name){nameWithOwner " + selection + "}}",
		"variables": variables,
	})
	if err != nil {
		return "invalid_request"
	}
	data, _, code := s.readHTTP(ctx, w, repo.Host, "graphql", body)
	if code != "" {
		return code
	}
	var envelope struct {
		Data   json.RawMessage
		Errors []graphQLReadError
	}
	if json.Unmarshal(data, &envelope) != nil || !onlyMissingRepository(envelope.Errors) ||
		len(envelope.Data) == 0 || envelope.Data[0] != '{' {
		return "malformedOutput"
	}
	var identity struct {
		Repository struct{ NameWithOwner string }
	}
	if json.Unmarshal(envelope.Data, &identity) != nil {
		return "malformedOutput"
	}
	if !s.answered(repo, identity.Repository.NameWithOwner) {
		s.invalidate(w)
		return "repositoryUnresolved"
	}
	if json.Unmarshal(envelope.Data, output) != nil {
		return "malformedOutput"
	}
	return ""
}

type graphQLReadError struct {
	Type string
	Path []any
}

// onlyMissingRepository reports whether GitHub answered in full, or left out nothing but a
// repository that is gone or hidden from the account.
func onlyMissingRepository(failures []graphQLReadError) bool {
	return !slices.ContainsFunc(failures, func(e graphQLReadError) bool {
		return e.Type != "NOT_FOUND" || len(e.Path) != 1 || e.Path[0] != "repository"
	})
}

func (s *Service) readHTTP(ctx context.Context, w *workflow, host, path string, input []byte) ([]byte, map[string]string, string) {
	request := remotegit.Request{Host: host, Path: path, Semantics: "read", HTTPMethod: "GET", ResponseLimit: 512 * 1024}
	var body io.ReadSeeker
	if input != nil {
		request.HTTPMethod, request.InputBytes = "POST", int64(len(input))
		body = bytes.NewReader(input)
	}
	var output bytes.Buffer
	emit := func(event remotegit.Event) error {
		_, err := output.Write(event.Data)
		return err
	}
	result := s.sendHTTP(ctx, w, request, body, emit)
	switch {
	case result.StatusCode == 401:
		return nil, nil, "authenticationRequired"
	case result.Failure != "":
		return nil, nil, result.Failure
	case result.StatusCode == 404:
		return nil, nil, "notFound"
	case result.StatusCode < 200 || result.StatusCode >= 300:
		return nil, nil, "http_status"
	default:
		return output.Bytes(), result.Headers, ""
	}
}
