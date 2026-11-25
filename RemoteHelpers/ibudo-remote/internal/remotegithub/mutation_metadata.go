package remotegithub

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"strings"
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

func (c *MutationCheckout) DeleteRemoteBranch(ctx context.Context, repository, fullRef string) bool {
	if !validRepositoryName(repository) || !headRef(fullRef) {
		return false
	}
	ref := strings.TrimPrefix(fullRef, "refs/heads/")
	ok, _ := c.mutate(ctx, "DELETE", "repos/"+repository+"/git/refs/heads/"+url.PathEscape(ref), nil, nil)
	return ok
}
