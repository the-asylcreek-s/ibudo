package remotegithub

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/url"
	"strconv"
	"strings"

	"ibudo-remote/internal/remotegit"
)

const maximumCommitAvatarBatch = 64

func avatarDestination(host, raw string) (*url.URL, error) {
	u, err := url.Parse(raw)
	if err != nil || !validHost(host) || len(raw) > 4096 || u.Scheme != "https" || u.User != nil || u.Fragment != "" || (u.Port() != "" && u.Port() != "443") {
		return nil, errors.New("invalid_avatar")
	}
	for _, part := range strings.Split(u.Path, "/") {
		if part == "." || part == ".." {
			return nil, errors.New("invalid_avatar")
		}
	}
	allowed := host == "github.com" && u.Hostname() == "avatars.githubusercontent.com"
	if host != "github.com" {
		allowed = u.Hostname() == host && strings.HasPrefix(u.Path, "/avatars/") || strings.HasSuffix(host, ".ghe.com") && u.Hostname() == "avatars."+host
	}
	if !allowed {
		return nil, errors.New("invalid_avatar")
	}
	return u, nil
}

func validCommitOIDs(commits []string) bool {
	if len(commits) == 0 || len(commits) > maximumCommitAvatarBatch {
		return false
	}
	seen := make(map[string]bool, len(commits))
	for _, oid := range commits {
		if len(oid) != 40 || seen[oid] {
			return false
		}
		for i := 0; i < len(oid); i++ {
			c := oid[i]
			if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
				return false
			}
		}
		seen[oid] = true
	}
	return true
}

func (s *Service) readAvatar(ctx context.Context, w *workflow, repo remotegit.GitHubRepository, rawURL string, result *ReadResult) string {
	if _, err := avatarDestination(repo.Host, rawURL); err != nil {
		return "invalid_request"
	}
	request := remotegit.Request{
		Method:        "github.avatar",
		Host:          repo.Host,
		Path:          rawURL,
		HTTPMethod:    "GET",
		Semantics:     "read",
		ResponseLimit: 512 * 1024,
	}
	var output bytes.Buffer
	emit := func(event remotegit.Event) error {
		_, err := output.Write(event.Data)
		return err
	}
	res := s.sendHTTP(ctx, w, request, nil, emit)
	switch {
	case res.Failure != "":
		return res.Failure
	case res.StatusCode == 404:
		return "notFound"
	case res.StatusCode < 200 || res.StatusCode >= 300:
		return "http_status"
	}
	result.Data, _ = json.Marshal(struct {
		Body []byte `json:"body"`
	}{Body: output.Bytes()})
	return ""
}

func (s *Service) readCommitAvatars(ctx context.Context, w *workflow, repo remotegit.GitHubRepository, commits []string, result *ReadResult) string {
	var definitions, selection strings.Builder
	variables := map[string]any{}
	variables["owner"], variables["name"], _ = strings.Cut(repo.NameWithOwner, "/")
	for i, oid := range commits {
		key := "oid" + strconv.Itoa(i)
		definitions.WriteString(",$" + key + ":GitObjectID!")
		variables[key] = oid
		selection.WriteString("c" + strconv.Itoa(i) + ":object(oid:$" + key + "){... on Commit{author{avatarUrl(size:64)}}} ")
	}
	body, err := json.Marshal(map[string]any{
		"query":     "query($owner:String!,$name:String!" + definitions.String() + "){repository(owner:$owner,name:$name){nameWithOwner " + selection.String() + "}}",
		"variables": variables,
	})
	if err != nil {
		return "invalid_request"
	}
	data, _, code := s.readHTTP(ctx, w, repo.Host, "graphql", body)
	if code != "" {
		return code
	}
	// Unpublished commits can produce partial GraphQL errors while other rows remain valid.
	var envelope struct {
		Data json.RawMessage `json:"data"`
	}
	if json.Unmarshal(data, &envelope) != nil || len(envelope.Data) == 0 || envelope.Data[0] != '{' {
		return "malformedOutput"
	}
	var identity struct {
		Repository struct{ NameWithOwner string }
	}
	if json.Unmarshal(envelope.Data, &identity) != nil {
		return "malformedOutput"
	}
	if !strings.EqualFold(identity.Repository.NameWithOwner, repo.NameWithOwner) {
		s.invalidate(w)
		return "repositoryUnresolved"
	}
	result.Data = envelope.Data
	return ""
}
