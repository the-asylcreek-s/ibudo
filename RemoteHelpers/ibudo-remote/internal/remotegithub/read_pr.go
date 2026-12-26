package remotegithub

import (
	"context"
	"encoding/json"
	"net/url"
	"strings"

	"ibudo-remote/internal/remotegit"
)

var metadataFields = map[string]string{
	"reviewer": `collaborators(first:10,query:$query) { nodes { login name } }
		owner { __typename ... on Organization { teams(first:10,query:$query) { nodes { slug name } } } }`,
	"assignee": `suggestedActors(first:10,query:$query,capabilities:CAN_BE_ASSIGNED) {
		nodes { __typename login ... on User { name } } }`,
	"label": `labels(first:20,query:$query,orderBy:{field:NAME,direction:ASC}) { nodes { name } }`,
}

func (s *Service) readPR(ctx context.Context, w *workflow, method string, request ReadRequest, remotes map[string]remotegit.GitHubRepository, result *ReadResult) string {
	var data struct {
		Repository json.RawMessage `json:"repository"`
		Viewer     json.RawMessage `json:"viewer,omitempty"`
	}
	repo := result.Repository
	if method == "github.pr.checksBatch" {
		return s.readChecksBatch(ctx, w, repo, request.Numbers, result)
	}
	if method == "github.pr.avatar" {
		return s.readAvatar(ctx, w, repo, request.AvatarURL, result)
	}
	if method == "github.pr.commitAvatars" {
		return s.readCommitAvatars(ctx, w, repo, request.Commits, result)
	}
	var definitions, viewer, selection string
	var variables map[string]any
	if method == "github.pr.current" || method == "github.pr.list" && request.Selection == "currentBranch" {
		remote, ref, code := s.upstreamHead(ctx, w)
		if code != "" {
			return code
		}
		if ref == "" {
			result.Data = json.RawMessage(`null`)
			if method == "github.pr.list" {
				result.Data = json.RawMessage(`{"repository":{"pullRequests":{"nodes":[]}}}`)
			}
			return ""
		}
		result.HeadRef = ref
		if head := remotes[remote]; head.Host == repo.Host {
			result.HeadRepository = &head
		}
		if method == "github.pr.current" {
			if result.HeadRepository == nil {
				return "repositoryUnresolved"
			}
			return s.currentPR(ctx, w, result)
		}
	}

	switch method {
	case "github.pr.repository":
		viewer, selection = "viewer { login }", repositoryFields
	case "github.pr.list":
		definitions = ",$states:[PullRequestState!],$head:String"
		selection = "pullRequests(first:30,states:$states,headRefName:$head,orderBy:{field:UPDATED_AT,direction:DESC}) { nodes {" + pullRequestFields + "} }"
		variables = map[string]any{"states": listStates[request.Filter]}
		if result.HeadRef != "" {
			variables["head"] = strings.TrimPrefix(result.HeadRef, "refs/heads/")
		}
	case "github.pr.detail":
		definitions = ",$number:Int!"
		selection = "pullRequest(number:$number) {" + pullRequestFields + "}"
		variables = map[string]any{"number": request.Number}
	case "github.pr.checks":
		definitions = ",$number:Int!,$cursor:String"
		selection = "pullRequest(number:$number) { " + checkContexts(true) + " }"
		variables = map[string]any{"number": request.Number}
		if request.Cursor != "" {
			variables["cursor"] = request.Cursor
		}
	case "github.pr.statusDetail":
		definitions = ",$number:Int!,$cursor:String"
		selection = "pullRequest(number:$number) { " + checkContexts(true) + statusDetailFields + "}"
		variables = map[string]any{"number": request.Number}
	case "github.pr.head":
		if request.Remote != "" {
			repo = remotes[request.Remote]
			if repo.Host != result.Repository.Host {
				return "repositoryUnresolved"
			}
		}
		result.HeadRepository, result.HeadRef = &repo, request.FullRef
		definitions = ",$qualifiedName:String!"
		selection = "owner { __typename login } ref(qualifiedName:$qualifiedName) { target { oid } }"
		variables = map[string]any{"qualifiedName": request.FullRef}
	case "github.pr.createMetadata":
		definitions = ",$query:String"
		selection = metadataFields[request.Field]
		variables = map[string]any{"query": request.Query}
		if request.Field == "reviewer" {
			viewer = "viewer { login }"
		}
	case "github.pr.mergeAuthority":
		definitions = ",$number:Int!"
		selection = `pullRequest(number:$number) { baseRefName viewerCanEnableAutoMerge
			mergeQueue { configuration { mergeMethod } } mergeQueueEntry { id state } autoMergeRequest { mergeMethod } }`
		variables = map[string]any{"number": request.Number}
	}
	var hinted chan rulesRead
	if method == "github.pr.mergeAuthority" && request.BaseRef != "" {
		// Buffered, so the goroutine ends even if the pull request read fails first.
		hinted = make(chan rulesRead, 1)
		go func() {
			rules, code := s.mergeRules(ctx, w, s.current(repo), request.BaseRef)
			hinted <- rulesRead{request.BaseRef, rules, code}
		}()
	}
	if code := s.graphQLRead(ctx, w, repo, definitions, viewer, selection, variables, &data); code != "" {
		return code
	}
	if request.Number != 0 {
		var fields struct {
			PullRequest *struct{ BaseRefName string }
		}
		if json.Unmarshal(data.Repository, &fields) != nil {
			return "malformedOutput"
		}
		if fields.PullRequest == nil {
			return "notFound"
		}
		if method == "github.pr.mergeAuthority" {
			read := rulesRead{baseRef: fields.PullRequest.BaseRefName}
			if hinted != nil {
				if early := <-hinted; early.baseRef == read.baseRef {
					read = early
				}
			}
			if read.rules == nil && read.code == "" {
				read.rules, read.code = s.mergeRules(ctx, w, s.current(repo), read.baseRef)
			}
			if read.code != "" {
				return read.code
			}
			result.Rules = read.rules
		}
	}
	result.Data, _ = json.Marshal(data)
	return ""
}

type rulesRead struct {
	baseRef string
	rules   json.RawMessage
	code    string
}

func (s *Service) upstreamHead(ctx context.Context, w *workflow) (remote, fullRef, code string) {
	branch, ok := s.readGit(ctx, w, true, "symbolic-ref", "-q", "HEAD")
	if !ok {
		return "", "", "repositoryUnresolved"
	}
	if branch == "" {
		return "", "", ""
	}
	tracking, ok := s.readGit(ctx, w, false, "for-each-ref", "--format=%(upstream:remotename)%09%(upstream:remoteref)", "--", branch)
	if !ok {
		return "", "", "repositoryUnresolved"
	}
	if tracking == "" {
		return "", "", ""
	}
	name, ref, found := strings.Cut(tracking, "\t")
	if !found || !headRef(ref) {
		return "", "", "repositoryUnresolved"
	}
	return name, ref, ""
}

func (s *Service) currentPR(ctx context.Context, w *workflow, result *ReadResult) string {
	var data struct {
		Repository struct {
			Ref *struct {
				Target                 struct{ OID string }
				AssociatedPullRequests struct{ Nodes []json.RawMessage }
			}
		}
	}
	selection := `ref(qualifiedName:$qualifiedName) { target { oid }
		associatedPullRequests(first:30,states:OPEN) { nodes { repository { nameWithOwner url }` + pullRequestFields + "} } }"
	if code := s.graphQLRead(ctx, w, *result.HeadRepository, ",$qualifiedName:String!", "", selection, map[string]any{"qualifiedName": result.HeadRef}, &data); code != "" {
		return code
	}
	result.Data = json.RawMessage(`null`)
	ref := data.Repository.Ref
	if ref == nil {
		return ""
	}
	if ref.Target.OID == "" {
		return "malformedOutput"
	}
	for _, node := range ref.AssociatedPullRequests.Nodes {
		var pr struct {
			Repository, HeadRepository     struct{ NameWithOwner string }
			State, HeadRefName, HeadRefOid string
		}
		if json.Unmarshal(node, &pr) != nil {
			return "malformedOutput"
		}
		if pr.State == "OPEN" && pr.HeadRefOid == ref.Target.OID &&
			pr.HeadRefName == strings.TrimPrefix(result.HeadRef, "refs/heads/") &&
			strings.EqualFold(pr.HeadRepository.NameWithOwner, s.current(*result.HeadRepository).NameWithOwner) &&
			strings.EqualFold(pr.Repository.NameWithOwner, s.current(result.Repository).NameWithOwner) {
			result.Data = node
			break
		}
	}
	return ""
}

func (s *Service) mergeRules(ctx context.Context, w *workflow, repo remotegit.GitHubRepository, baseRef string) (json.RawMessage, string) {
	if !headRef("refs/heads/" + baseRef) {
		return nil, "mergeQueueAuthorityUnavailable"
	}
	path := "repos/" + repo.NameWithOwner + "/rules/branches/" + url.PathEscape(baseRef) + "?per_page=100"
	body, headers, code := s.readHTTP(ctx, w, repo.Host, path, nil)
	if code != "" {
		return nil, code
	}
	var rules []struct {
		Type       string `json:"type"`
		Parameters *struct {
			AllowedMergeMethods []string `json:"allowed_merge_methods,omitempty"`
			MergeMethod         string   `json:"merge_method,omitempty"`
		} `json:"parameters,omitempty"`
	}
	if json.Unmarshal(body, &rules) != nil || rules == nil || len(rules) >= 100 ||
		strings.Contains(headers["link"], `rel="next"`) {
		return nil, "mergeQueueAuthorityUnavailable"
	}
	data, _ := json.Marshal(rules)
	return data, ""
}
