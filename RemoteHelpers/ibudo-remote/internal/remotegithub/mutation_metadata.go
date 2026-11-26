package remotegithub

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"

	"ibudo-remote/internal/remotegit"
)

// ApplyMetadata shares the create receipt's partial-success semantics. The
// checkpoint callback must durably record each effect before it is attempted.
func (c *MutationCheckout) ApplyMetadata(ctx context.Context, number int, assignees, labels, reviewers []string, checkpoint func(string) bool) bool {
	complete := true
	path := "repos/" + c.Base.NameWithOwner
	issue := map[string][]string{}
	for _, login := range assignees {
		if login == "@me" {
			var viewer struct{ Login string }
			data, _, code := c.service.readHTTP(ctx, c.work, c.Base.Host, "user", nil)
			if code != "" || json.Unmarshal(data, &viewer) != nil || viewer.Login == "" {
				complete = false
				continue
			}
			login = viewer.Login
		}
		issue["assignees"] = append(issue["assignees"], login)
	}
	if len(labels) > 0 {
		issue["labels"] = labels
	}
	if len(issue) > 0 {
		if !checkpoint("issue_metadata") {
			return false
		}
		ok, _ := c.mutate(ctx, "PATCH", fmt.Sprintf("%s/issues/%d", path, number), issue, nil)
		complete = complete && ok
	}
	owner, _, _ := strings.Cut(c.Base.NameWithOwner, "/")
	var users, teams []string
	for _, handle := range reviewers {
		org, team, found := strings.Cut(handle, "/")
		switch {
		case !found:
			users = append(users, handle)
		case strings.EqualFold(org, owner) && team != "" && !strings.Contains(team, "/"):
			teams = append(teams, team)
		default:
			complete = false
		}
	}
	if len(users)+len(teams) > 0 {
		if !checkpoint("reviewers") {
			return false
		}
		payload := map[string][]string{"reviewers": users, "team_reviewers": teams}
		if users == nil {
			payload["reviewers"] = []string{}
		}
		if teams == nil {
			payload["team_reviewers"] = []string{}
		}
		ok, _ := c.mutate(ctx, "POST", fmt.Sprintf("%s/pulls/%d/requested_reviewers", path, number), payload, nil)
		complete = complete && ok
	}
	return complete
}

const remoteBranchDeletionFields = "id owner { login } defaultBranchRef { name }"

type remoteBranchDeletionRepository struct {
	ID               string
	Owner            struct{ Login string }
	DefaultBranchRef *struct{ Name string }
}

func (r remoteBranchDeletionRepository) deletionTarget(repository string) (id, defaultRef, code string) {
	owner, _, _ := strings.Cut(repository, "/")
	if r.ID == "" || !strings.EqualFold(r.Owner.Login, owner) || r.DefaultBranchRef == nil || r.DefaultBranchRef.Name == "" {
		return "", "", "malformedOutput"
	}
	return r.ID, "refs/heads/" + r.DefaultBranchRef.Name, ""
}

func (c *MutationCheckout) RemoteBranchDeletionTarget(ctx context.Context, repository string) (id, defaultRef, code string) {
	if !validRepositoryName(repository) {
		return "", "", "invalid_request"
	}
	repo := remotegit.GitHubRepository{Host: c.Base.Host, NameWithOwner: repository}
	var data struct {
		Repository remoteBranchDeletionRepository
	}
	code = c.service.graphQLRead(ctx, c.work, repo, "", "", remoteBranchDeletionFields, nil, &data)
	if code != "" {
		return "", "", code
	}
	return data.Repository.deletionTarget(repository)
}

func (c *MutationCheckout) DeleteRemoteBranch(ctx context.Context, repositoryID, fullRef, oid string) bool {
	if repositoryID == "" || !headRef(fullRef) || oid == "" {
		return false
	}
	body := map[string]any{
		"query": "mutation($input:UpdateRefsInput!){updateRefs(input:$input){__typename}}",
		"variables": map[string]any{"input": map[string]any{
			"repositoryId": repositoryID,
			"refUpdates": []map[string]string{{
				"name": fullRef, "beforeOid": strings.ToLower(oid),
				"afterOid": "0000000000000000000000000000000000000000",
			}},
		}},
	}
	var response struct {
		Data struct {
			UpdateRefs struct {
				Type string `json:"__typename"`
			}
		}
		Errors []json.RawMessage
	}
	ok, _ := c.mutate(ctx, "POST", "graphql", body, &response)
	return ok && len(response.Errors) == 0 && response.Data.UpdateRefs.Type == "UpdateRefsPayload"
}
