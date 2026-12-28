package github

import (
	"context"
	"encoding/json"

	"ibudo-remote/gitrepository"

	"ibudo-terminal-server/internal/git"
)

var ReadMethods = []string{
	"github.pr.repository", "github.pr.list", "github.pr.current", "github.pr.detail",
	"github.pr.checks", "github.pr.checksBatch", "github.pr.statusDetail", "github.pr.head", "github.pr.createMetadata",
	"github.pr.mergeAuthority", "github.pr.avatar", "github.pr.commitAvatars",
}

type Reader interface {
	ReadGitHub(context.Context, string, json.RawMessage) (gitrepository.GitHubReadResult, string)
}

func ReaderFor(g *git.Service) Reader {
	if g == nil {
		return nil
	}
	reader, _ := g.Executor.(Reader)
	return reader
}
