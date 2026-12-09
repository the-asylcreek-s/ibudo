package remotegithub

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"slices"
	"strings"
	"time"

	"ibudo-remote/internal/remotegit"
)

// MutationCheckout holds one owner environment and its private token cache.
type MutationCheckout struct {
	service *Service
	work    *workflow
	Base    remotegit.GitHubRepository
	remotes map[string]remotegit.GitHubRepository
}

func (s *Service) OpenMutationCheckout(ctx context.Context, token, root string) (*MutationCheckout, string) {
	if !s.git.ValidateCheckoutBinding(ctx, token, root) {
		return nil, "invalid_repository"
	}
	env, err := s.ownerEnvironment(ctx, root)
	if err != nil {
		return nil, readFailure(ctx, "environmentUnavailable")
	}
	w := &workflow{root: root, repository: token, environment: env, tokens: map[string]string{}}
	remotes, base, code := s.readRepositories(ctx, w)
	if code != "" {
		return nil, readFailure(ctx, code)
	}
	return &MutationCheckout{s, w, base, remotes}, ""
}

func (c *MutationCheckout) Remote(name string) remotegit.GitHubRepository {
	return c.remotes[name]
}

func (c *MutationCheckout) PushRemoteMatches(ctx context.Context, name string) bool {
	return c.remoteURLMatches(ctx, name, "remote", "get-url", "--push", "--all", "--", name)
}

func (c *MutationCheckout) FetchRemoteMatches(ctx context.Context, name string) bool {
	return c.remoteURLMatches(ctx, name, "remote", "get-url", "--", name)
}

func (c *MutationCheckout) remoteURLMatches(ctx context.Context, name string, args ...string) bool {
	urls, ok := c.ReadGit(ctx, false, args...)
	if !ok || strings.Contains(urls, "\n") {
		return false
	}
	repo, ok := c.service.readRemote(ctx, c.work, urls)
	return ok && repo == c.Remote(name)
}

func (c *MutationCheckout) ReadGit(ctx context.Context, optional bool, args ...string) (string, bool) {
	return c.service.readGit(ctx, c.work, optional, args...)
}

func (c *MutationCheckout) Git(ctx context.Context, args ...string) (string, remotegit.Result) {
	var stdout strings.Builder
	result := c.service.git.Execute(ctx, remotegit.Request{
		Method: "git.run", Repository: c.work.repository, Root: c.work.root, Arguments: args,
		Snapshot: c.work.environment, Environment: map[string]string{"GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1", "LC_ALL": "C"},
		TimeoutMS: 30000, StdoutLimit: 65536,
	}, nil, func(event remotegit.Event) error {
		if event.Kind == "stdout" {
			stdout.Write(event.Data)
		}
		return nil
	})
	return strings.TrimSpace(stdout.String()), result
}

type MutationPR struct {
	ID, State, BaseRefName, HeadRefName, HeadRefOid string
	Mergeable, MergeStateStatus                     string
	Number                                          int
	IsDraft, Merged                                 bool
	HeadRepository                                  struct{ NameWithOwner string }
}

func (c *MutationCheckout) PullRequest(ctx context.Context, number int) (MutationPR, string) {
	var data struct {
		Repository struct{ PullRequest json.RawMessage }
	}
	code := c.service.graphQLRead(ctx, c.work, c.Base, ",$number:Int!", "",
		"pullRequest(number:$number) { id "+pullRequestFields+" }", map[string]any{"number": number}, &data)
	if code != "" {
		return MutationPR{}, code
	}
	return decodeMutationPR(data.Repository.PullRequest, number)
}

func decodeMutationPR(data json.RawMessage, number int) (MutationPR, string) {
	var wire struct {
		MutationPR
		HeadRepository json.RawMessage `json:"headRepository"`
	}
	if json.Unmarshal(data, &wire) != nil {
		return MutationPR{}, "malformedOutput"
	}
	pr := wire.MutationPR
	switch {
	case pr.Number != number || pr.ID == "" || pr.State == "":
		return pr, "notFound"
	case json.Unmarshal(wire.HeadRepository, &pr.HeadRepository) != nil ||
		string(wire.HeadRepository) != "null" && pr.HeadRepository.NameWithOwner == "":
		return pr, "malformedOutput"
	}
	return pr, ""
}

type MutationMergeSnapshot struct {
	MutationPR
	wire  mutationMergeRepository
	rules json.RawMessage
}

type mutationMergeRepository struct {
	remoteBranchDeletionRepository
	MergeCommitAllowed, SquashMergeAllowed, RebaseMergeAllowed json.RawMessage
	PullRequest                                                json.RawMessage
}

const mutationQueueFields = `
	viewerCanEnableAutoMerge mergeQueue { configuration { mergeMethod } }
	mergeQueueEntry { id state } autoMergeRequest { mergeMethod }`

func (c *MutationCheckout) MergeSnapshot(ctx context.Context, number int, base string) (MutationMergeSnapshot, string) {
	// The rules and the PR are read together, so the check rollup is still
	// read right before dispatch without waiting for the rules first.
	var rules json.RawMessage
	rulesRead := make(chan struct{})
	go func() {
		defer close(rulesRead)
		rules, _ = c.service.mergeRules(ctx, c.work, c.Base, base)
	}()
	defer func() { <-rulesRead }()
	var data struct{ Repository mutationMergeRepository }
	code := c.service.graphQLRead(ctx, c.work, c.Base, ",$number:Int!", "",
		remoteBranchDeletionFields+` mergeCommitAllowed squashMergeAllowed rebaseMergeAllowed pullRequest(number:$number) {
			id `+pullRequestFields+mutationQueueFields+` commits(last:1) { nodes { commit { oid statusCheckRollup { state } } } }
		}`, map[string]any{"number": number}, &data)
	if code != "" {
		return MutationMergeSnapshot{}, code
	}
	pr, code := decodeMutationPR(data.Repository.PullRequest, number)
	<-rulesRead
	return MutationMergeSnapshot{pr, data.Repository, rules}, code
}

func (s MutationMergeSnapshot) RemoteBranchDeletionTarget(repository string) (id, defaultRef, code string) {
	return s.wire.deletionTarget(repository)
}

type MutationMergeAuthority struct {
	BaseRefName              string
	ViewerCanEnableAutoMerge *bool
	MergeQueue               *struct{ Configuration struct{ MergeMethod string } }
	MergeQueueEntry          *struct{ ID, State string }
	AutoMergeRequest         *struct{ MergeMethod string }
}

func (c *MutationCheckout) MergeAuthority(ctx context.Context, number int, base, method string) (MutationMergeAuthority, string) {
	var data struct {
		Repository struct{ PullRequest json.RawMessage }
	}
	code := c.service.graphQLRead(ctx, c.work, c.Base, ",$number:Int!", "",
		"pullRequest(number:$number) { baseRefName "+mutationQueueFields+" }",
		map[string]any{"number": number}, &data)
	if code != "" {
		return MutationMergeAuthority{}, code
	}
	pr, code := decodeMergeAuthority(data.Repository.PullRequest, base)
	if code != "" {
		return pr, code
	}
	rules, _ := c.service.mergeRules(ctx, c.work, c.Base, base)
	return pr, pr.checkRules(rules, method)
}

func (s MutationMergeSnapshot) MergeAuthority(method string) (MutationMergeAuthority, string) {
	pr, code := decodeMergeAuthority(s.wire.PullRequest, s.BaseRefName)
	if code != "" {
		return pr, code
	}
	return pr, pr.checkRules(s.rules, method)
}

func decodeMergeAuthority(data json.RawMessage, base string) (MutationMergeAuthority, string) {
	var pr MutationMergeAuthority
	var fields map[string]json.RawMessage
	if json.Unmarshal(data, &pr) != nil ||
		json.Unmarshal(data, &fields) != nil ||
		pr.BaseRefName != base || fields["mergeQueue"] == nil || fields["mergeQueueEntry"] == nil ||
		fields["autoMergeRequest"] == nil || fields["viewerCanEnableAutoMerge"] == nil {
		return pr, "mergeQueueAuthorityUnavailable"
	}
	return pr, ""
}

func (pr MutationMergeAuthority) checkRules(rules json.RawMessage, method string) string {
	var list []struct {
		Type       string
		Parameters struct {
			AllowedMergeMethods []string `json:"allowed_merge_methods"`
			MergeMethod         string   `json:"merge_method"`
		}
	}
	if json.Unmarshal(rules, &list) != nil {
		return "mergeQueueAuthorityUnavailable"
	}
	for _, rule := range list {
		switch rule.Type {
		case "merge_queue":
			if pr.MergeQueue == nil || !strings.EqualFold(pr.MergeQueue.Configuration.MergeMethod, rule.Parameters.MergeMethod) {
				return "mergeQueueAuthorityUnavailable"
			}
		case "pull_request":
			if pr.MergeQueue == nil && !slices.ContainsFunc(rule.Parameters.AllowedMergeMethods, func(candidate string) bool {
				return strings.EqualFold(candidate, method)
			}) {
				return "merge_not_authorized"
			}
		case "required_linear_history":
			if pr.MergeQueue == nil && method == "merge" {
				return "merge_not_authorized"
			}
		}
	}
	return ""
}

func (s MutationMergeSnapshot) OrdinaryMergeAllowed(method string) bool {
	var pr struct {
		Commits struct {
			Nodes []struct {
				Commit struct {
					OID               string
					StatusCheckRollup *struct{ State string }
				}
			}
		}
	}
	if json.Unmarshal(s.wire.PullRequest, &pr) != nil {
		return false
	}
	nodes := pr.Commits.Nodes
	if len(nodes) != 1 || !strings.EqualFold(nodes[0].Commit.OID, s.HeadRefOid) {
		return false
	}
	rollup := nodes[0].Commit.StatusCheckRollup
	if rollup != nil && rollup.State != "SUCCESS" {
		return false
	}
	var merge, squash, rebase bool
	if !decodeMergeAllowed(s.wire.MergeCommitAllowed, &merge) ||
		!decodeMergeAllowed(s.wire.SquashMergeAllowed, &squash) ||
		!decodeMergeAllowed(s.wire.RebaseMergeAllowed, &rebase) {
		return false
	}
	return map[string]bool{"merge": merge, "squash": squash, "rebase": rebase}[method]
}

func decodeMergeAllowed(data json.RawMessage, allowed *bool) bool {
	return len(data) == 0 || json.Unmarshal(data, allowed) == nil
}

type MutationBranch struct {
	OID, OwnerKind, DefaultRef string
}

func (c *MutationCheckout) Branch(ctx context.Context, repository, fullRef string) (MutationBranch, string) {
	var branch MutationBranch
	if !validRepositoryName(repository) || !headRef(fullRef) {
		return branch, "invalid_request"
	}
	repo := remotegit.GitHubRepository{Host: c.Base.Host, NameWithOwner: repository}
	// Missing ref and a malformed or inaccessible response are different facts.
	var response struct {
		Repository struct {
			Owner struct {
				Login string
				Kind  string `json:"__typename"`
			}
			DefaultBranchRef *struct{ Name string }
			Ref              json.RawMessage
		}
	}
	code := c.service.graphQLRead(ctx, c.work, repo, ",$ref:String!", "",
		"owner { login __typename } defaultBranchRef { name } ref(qualifiedName:$ref) { target { oid } }",
		map[string]any{"ref": fullRef}, &response)
	if code != "" {
		return branch, code
	}
	owner, _, _ := strings.Cut(repository, "/")
	r := response.Repository
	if !strings.EqualFold(r.Owner.Login, owner) || len(r.Ref) == 0 {
		return branch, "malformedOutput"
	}
	branch.OwnerKind = r.Owner.Kind
	if r.DefaultBranchRef != nil && r.DefaultBranchRef.Name != "" {
		branch.DefaultRef = "refs/heads/" + r.DefaultBranchRef.Name
	}
	if string(r.Ref) != "null" {
		var ref struct{ Target struct{ OID string } }
		if json.Unmarshal(r.Ref, &ref) != nil || ref.Target.OID == "" {
			return branch, "malformedOutput"
		}
		branch.OID = ref.Target.OID
	}
	return branch, ""
}

// FindCreation checks the base repository and both head identity and object ID.
// An open PR with the same branch but a different SHA also blocks creation.
func (c *MutationCheckout) FindCreation(ctx context.Context, base, repository, head, oid string) (number int, open bool, code string) {
	var data struct {
		Repository struct {
			PullRequests *struct {
				Nodes    []MutationPR
				PageInfo *struct {
					HasNextPage bool
					EndCursor   string
				}
			}
		}
	}
	var cursor string
	for range 10 {
		code = c.service.graphQLRead(ctx, c.work, c.Base, ",$base:String!,$head:String!,$cursor:String", "",
			`pullRequests(first:30,baseRefName:$base,headRefName:$head,after:$cursor,orderBy:{field:CREATED_AT,direction:DESC}) {
				pageInfo { hasNextPage endCursor } nodes { number state baseRefName headRefName headRefOid headRepository { nameWithOwner } } }`,
			map[string]any{"base": base, "head": head, "cursor": nullableCursor(cursor)}, &data)
		if code != "" {
			return 0, false, code
		}
		page := data.Repository.PullRequests
		if page == nil || page.PageInfo == nil || page.Nodes == nil {
			return 0, false, "malformedOutput"
		}
		for _, pr := range page.Nodes {
			if pr.Number > 0 && pr.BaseRefName == base && pr.HeadRefName == head &&
				strings.EqualFold(pr.HeadRepository.NameWithOwner, repository) {
				open = open || pr.State == "OPEN"
				if strings.EqualFold(pr.HeadRefOid, oid) && (pr.State == "OPEN" || pr.State == "MERGED" || pr.State == "CLOSED") && pr.Number > number {
					number = pr.Number
				}
			}
		}
		if !page.PageInfo.HasNextPage {
			return number, open, ""
		}
		if page.PageInfo.EndCursor == "" || page.PageInfo.EndCursor == cursor {
			break
		}
		cursor = page.PageInfo.EndCursor
	}
	return 0, false, "incompleteRead"
}

func nullableCursor(value string) any {
	if value == "" {
		return nil
	}
	return value
}

const MutationInputLimit = 1024 * 1024

func (c *MutationCheckout) mutate(ctx context.Context, method, path string, input any, output any) (ok bool, refusal string) {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	var body []byte
	if input != nil {
		var err error
		body, err = json.Marshal(input)
		if err != nil || len(body) > MutationInputLimit {
			return false, "invalidRequest"
		}
	}
	request := remotegit.Request{Host: c.Base.Host, Path: path, HTTPMethod: method,
		Semantics: "mutation", InputBytes: int64(len(body)), ResponseLimit: 512 * 1024}
	var inputReader io.ReadSeeker
	if len(body) > 0 {
		inputReader = bytes.NewReader(body)
	}
	var response bytes.Buffer
	result := c.service.sendHTTP(ctx, c.work, request, inputReader, func(event remotegit.Event) error {
		_, err := response.Write(event.Data)
		return err
	})
	if result.Outcome == "notDispatched" {
		return false, readFailure(ctx, result.Failure)
	}
	switch result.StatusCode {
	case 400, 401, 403, 404, 405, 409, 412, 413, 415, 422, 429:
		return false, "github_rejected"
	}
	if result.Failure != "" || result.StatusCode < 200 || result.StatusCode >= 300 {
		return false, ""
	}
	return output == nil || json.Unmarshal(response.Bytes(), output) == nil, ""
}

func (c *MutationCheckout) createPayload(base, head, headRepository, title, body string, draft bool) map[string]any {
	owner, name, _ := strings.Cut(headRepository, "/")
	input := map[string]any{"base": base, "head": head, "title": title, "body": body, "draft": draft}
	if !strings.EqualFold(headRepository, c.Base.NameWithOwner) {
		input["head"] = owner + ":" + head
		if baseOwner, _, _ := strings.Cut(c.Base.NameWithOwner, "/"); strings.EqualFold(baseOwner, owner) {
			input["head_repo"] = name
		}
	}
	return input
}

func (c *MutationCheckout) CreateInputFits(base, head, headRepository, title, body string, draft bool) bool {
	payload, _ := json.Marshal(c.createPayload(base, head, headRepository, title, body, draft))
	return len(payload) <= MutationInputLimit
}

func (c *MutationCheckout) Create(ctx context.Context, base, head, headRepository, title, body string, draft bool) (int, string) {
	input := c.createPayload(base, head, headRepository, title, body, draft)
	var pr struct{ Number int }
	ok, refusal := c.mutate(ctx, "POST", "repos/"+c.Base.NameWithOwner+"/pulls", input, &pr)
	if !ok {
		return 0, refusal
	}
	return pr.Number, ""
}

func (c *MutationCheckout) Close(ctx context.Context, number int) (bool, string) {
	var pr struct {
		Number int
		State  string
	}
	ok, refusal := c.mutate(ctx, "PATCH", fmt.Sprintf("repos/%s/pulls/%d", c.Base.NameWithOwner, number),
		map[string]string{"state": "closed"}, &pr)
	return ok && pr.Number == number && pr.State == "closed", refusal
}

func (c *MutationCheckout) Merge(ctx context.Context, id, oid, method string, deferred bool) (MutationPR, string) {
	operation, inputType := "mergePullRequest", "MergePullRequestInput"
	fields := "id state merged headRefOid headRefName headRepository { nameWithOwner } baseRefName"
	if deferred {
		operation, inputType = "enablePullRequestAutoMerge", "EnablePullRequestAutoMergeInput"
		fields = "id"
	}
	body := map[string]any{
		"query": "mutation($input:" + inputType + "!){" + operation + "(input:$input){pullRequest{" + fields + "}}}",
		"variables": map[string]any{"input": map[string]string{
			"pullRequestId": id, "expectedHeadOid": oid, "mergeMethod": strings.ToUpper(method),
		}},
	}
	var response struct {
		Data   map[string]struct{ PullRequest MutationPR }
		Errors []json.RawMessage
	}
	ok, refusal := c.mutate(ctx, "POST", "graphql", body, &response)
	pr := response.Data[operation].PullRequest
	if !ok || len(response.Errors) != 0 || pr.ID != id {
		return MutationPR{}, refusal
	}
	return pr, ""
}
