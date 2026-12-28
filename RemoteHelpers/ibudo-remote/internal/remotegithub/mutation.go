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

// MutationCheckout shares the checkout's read context: the owner environment, the remotes
// and the token cache. The context is dropped when GitHub rejects its credentials or the
// repository stops resolving, and after readContextTTL.
type MutationCheckout struct {
	service *Service
	work    *workflow
	Base    remotegit.GitHubRepository
	base    remotegit.GitHubRepository // as the remote names it
	remotes map[string]remotegit.GitHubRepository
}

func (s *Service) OpenMutationCheckout(ctx context.Context, token, root string) (*MutationCheckout, string) {
	if !s.git.ValidateCheckoutBinding(ctx, token, root) {
		return nil, "invalid_repository"
	}
	shared, code := s.readContext(ctx, ReadRequest{Root: root, Repository: token})
	if code != "" {
		return nil, readFailure(ctx, code)
	}
	return &MutationCheckout{s, shared.w, s.current(shared.base), shared.base, shared.remotes}, ""
}

func (c *MutationCheckout) Remote(name string) remotegit.GitHubRepository {
	return c.service.current(c.remotes[name])
}

// RemoteAddress returns a remote's repository under the name its address has, which stays the same
// while names are learned or forgotten.
func (c *MutationCheckout) RemoteAddress(name string) remotegit.GitHubRepository {
	return c.remotes[name]
}

// BelongsTo reports whether the checkout's repository is the one GitHub calls name.
func (c *MutationCheckout) BelongsTo(ctx context.Context, host, name string) bool {
	if !c.service.leadsTo(ctx, c.work, c.base, name) {
		return false
	}
	c.Base = c.service.current(c.base)
	return c.Base.Host == host && c.Base.NameWithOwner == name
}

// RemoteIs reports whether a remote's repository is the one GitHub calls name.
func (c *MutationCheckout) RemoteIs(ctx context.Context, remote, name string) bool {
	repo := c.remotes[remote]
	return repo.Host == c.Base.Host && c.service.leadsTo(ctx, c.work, repo, name)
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
	return ok && (repo == c.remotes[name] ||
		repo.Host == c.Base.Host && c.service.leadsTo(ctx, c.work, repo, c.Remote(name).NameWithOwner))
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
		"pullRequest(number:$number) { id "+mutationPullRequestFields+" }", map[string]any{"number": number}, &data)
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

// The merge guard also reads GitHub's merge state, which the typed reads leave to the checks.
const mutationPullRequestFields = pullRequestFields + " mergeStateStatus "

const mutationQueueFields = `
	viewerCanEnableAutoMerge mergeQueue { configuration { mergeMethod } }
	mergeQueueEntry { id state } autoMergeRequest { mergeMethod }`

func (c *MutationCheckout) MergeSnapshot(ctx context.Context, number int, base string) (MutationMergeSnapshot, string) {
	// Read the rules before the PR so the check rollup is fresh at dispatch.
	rules, _ := c.service.mergeRules(ctx, c.work, c.Base, base)
	var data struct{ Repository mutationMergeRepository }
	code := c.service.graphQLRead(ctx, c.work, c.Base, ",$number:Int!", "",
		remoteBranchDeletionFields+` mergeCommitAllowed squashMergeAllowed rebaseMergeAllowed pullRequest(number:$number) {
			id `+mutationPullRequestFields+mutationQueueFields+` commits(last:1) { nodes { commit { oid statusCheckRollup { state } } } }
		}`, map[string]any{"number": number}, &data)
	if code != "" {
		return MutationMergeSnapshot{}, code
	}
	pr, code := decodeMutationPR(data.Repository.PullRequest, number)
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
	owner, _, _ := strings.Cut(c.service.current(repo).NameWithOwner, "/")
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

// MutationRefusal is set only when GitHub certainly did not apply the mutation.
type MutationRefusal struct {
	Code string
	// Message is GitHub's own reason, when it gave one.
	Message string
}

const maxRefusalMessageBytes = 2048

// refusalMessage reads the reason from a REST or GraphQL error body.
func refusalMessage(body []byte) string {
	var reply struct {
		Message string
		Errors  []json.RawMessage
	}
	if json.Unmarshal(body, &reply) != nil {
		return ""
	}
	var reasons []string
	for _, raw := range reply.Errors {
		var detail struct{ Message string }
		if json.Unmarshal(raw, &detail) != nil {
			_ = json.Unmarshal(raw, &detail.Message)
		}
		if detail.Message != "" {
			reasons = append(reasons, detail.Message)
		}
	}
	if len(reasons) == 0 {
		reasons = []string{reply.Message}
	}
	return joinRefusalReasons(reasons)
}

func joinRefusalReasons(reasons []string) string {
	message := strings.Join(reasons, " ")
	if len(message) > maxRefusalMessageBytes {
		message = strings.ToValidUTF8(message[:maxRefusalMessageBytes], "")
	}
	return message
}

func (c *MutationCheckout) mutate(ctx context.Context, method, path string, input any, output any) (ok bool, refusal MutationRefusal) {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	var body []byte
	if input != nil {
		var err error
		body, err = json.Marshal(input)
		if err != nil || len(body) > MutationInputLimit {
			return false, MutationRefusal{Code: "invalidRequest"}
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
		return false, MutationRefusal{Code: readFailure(ctx, result.Failure)}
	}
	switch result.StatusCode {
	case 400, 401, 403, 404, 405, 409, 412, 413, 415, 422, 429:
		return false, MutationRefusal{Code: "github_rejected", Message: refusalMessage(response.Bytes())}
	}
	if result.Failure != "" || result.StatusCode < 200 || result.StatusCode >= 300 {
		return false, MutationRefusal{}
	}
	return output == nil || json.Unmarshal(response.Bytes(), output) == nil, MutationRefusal{}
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

func (c *MutationCheckout) Create(ctx context.Context, base, head, headRepository, title, body string, draft bool) (int, MutationRefusal) {
	input := c.createPayload(base, head, headRepository, title, body, draft)
	var pr struct{ Number int }
	ok, refusal := c.mutate(ctx, "POST", "repos/"+c.Base.NameWithOwner+"/pulls", input, &pr)
	if !ok {
		return 0, refusal
	}
	return pr.Number, MutationRefusal{}
}

func (c *MutationCheckout) Close(ctx context.Context, number int) (bool, MutationRefusal) {
	var pr struct {
		Number int
		State  string
	}
	ok, refusal := c.mutate(ctx, "PATCH", fmt.Sprintf("repos/%s/pulls/%d", c.Base.NameWithOwner, number),
		map[string]string{"state": "closed"}, &pr)
	return ok && pr.Number == number && pr.State == "closed", refusal
}

func (c *MutationCheckout) Merge(ctx context.Context, id, oid, method string, deferred bool) (MutationPR, MutationRefusal) {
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
	type graphQLError struct{ Type, Message string }
	var response struct {
		Data   map[string]*struct{ PullRequest MutationPR }
		Errors []graphQLError
	}
	ok, refusal := c.mutate(ctx, "POST", "graphql", body, &response)
	payload := response.Data[operation]
	if ok && payload == nil && len(response.Errors) != 0 && !slices.ContainsFunc(response.Errors, func(e graphQLError) bool {
		return e.Type != "UNPROCESSABLE" && e.Type != "FORBIDDEN" && e.Type != "NOT_FOUND"
	}) {
		// GitHub answers a refused merge with HTTP 200. Any other error leaves the outcome unknown.
		reasons := make([]string, len(response.Errors))
		for index, e := range response.Errors {
			reasons[index] = e.Message
		}
		return MutationPR{}, MutationRefusal{Code: "github_rejected", Message: joinRefusalReasons(reasons)}
	}
	if payload == nil {
		return MutationPR{}, refusal
	}
	pr := payload.PullRequest
	if !ok || len(response.Errors) != 0 || pr.ID != id {
		return MutationPR{}, refusal
	}
	return pr, MutationRefusal{}
}
