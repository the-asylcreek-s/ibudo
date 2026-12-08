package main

import (
	"context"
	"encoding/json"

	"ibudo-remote/gitrepository"
)

var hostGitHubReadMethods = []string{
	"github.pr.repository", "github.pr.list", "github.pr.current", "github.pr.detail",
	"github.pr.checks", "github.pr.head", "github.pr.createMetadata", "github.pr.mergeAuthority",
}

type hostGitHubReader interface {
	ReadGitHub(context.Context, string, json.RawMessage) (gitrepository.GitHubReadResult, string)
}

func (h *hostServices) githubReader() hostGitHubReader {
	if h.git == nil {
		return nil
	}
	reader, _ := h.git.Executor.(hostGitHubReader)
	return reader
}
