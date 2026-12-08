package server

import (
	"context"
	"encoding/json"
	"os/exec"
	"path/filepath"
	"testing"
	"time"

	"ibudo-remote/gitrepository"

	"ibudo-terminal-server/internal/git"
)

func gitFixture(t *testing.T) (*git.Service, gitrepository.Repository) {
	t.Helper()
	root := t.TempDir()
	if output, err := exec.Command("git", "init", root).CombinedOutput(); err != nil {
		t.Fatalf("init: %s %v", output, err)
	}
	root, _ = filepath.EvalSymlinks(root)
	g := git.New()
	t.Cleanup(g.Executor.Close)
	result := g.Executor.Execute(context.Background(), gitrepository.Request{Method: "git.discover", CWD: root}, nil, func(gitrepository.Event) error { return nil })
	if len(result.Repositories) != 1 {
		t.Fatalf("discover: %+v", result)
	}
	return g, result.Repositories[0]
}

func gitCall(g *git.Service, method string, r git.Request) (any, string) {
	data, _ := json.Marshal(r)
	return g.Execute(context.Background(), method, data, false)
}

func gitLease(t *testing.T, g *git.Service, repo gitrepository.Repository, owner string) string {
	t.Helper()
	value, code := gitCall(g, "git.lease.acquire", git.Request{Owner: owner, Repository: repo.Token, Root: repo.Root, OperationID: "workflow"})
	if code != "" {
		t.Fatal(code)
	}
	data, _ := json.Marshal(value)
	var decoded struct{ Lease string }
	_ = json.Unmarshal(data, &decoded)
	return decoded.Lease
}

func gitWait(t *testing.T, g *git.Service, r git.Request) git.Status {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		value, code := gitCall(g, "git.command.status", git.Request{Owner: r.Owner, ID: r.ID, Repository: r.Request.Repository, Root: r.Request.Root})
		if code != "" {
			t.Fatal(code)
		}
		status := value.(git.Status)
		if status.State == "completed" {
			return status
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("command did not finish")
	return git.Status{}
}
