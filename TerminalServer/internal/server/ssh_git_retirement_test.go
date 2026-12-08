package server

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"ibudo-remote/gitrepository"

	"ibudo-terminal-server/internal/git"
)

func TestSSHGitBudgetRolloverDrainsAcceptedCommitWithoutReplay(t *testing.T) {
	t.Parallel()
	g, remote, repo := sshGitFixture(t)
	for _, args := range [][]string{{"config", "user.email", "test@example.invalid"}, {"config", "user.name", "Test"}} {
		if output, err := exec.Command("git", append([]string{"-C", repo.Root}, args...)...).CombinedOutput(); err != nil {
			t.Fatal(string(output), err)
		}
	}
	if err := os.WriteFile(filepath.Join(repo.Root, "file"), []byte("content"), 0600); err != nil {
		t.Fatal(err)
	}
	if output, err := exec.Command("git", "-C", repo.Root, "add", "file").CombinedOutput(); err != nil {
		t.Fatal(string(output), err)
	}
	hook := []byte("#!/bin/sh\nprintf 'run\\n' >> .git/hook-runs\nwhile [ ! -f .git/release-commit ]; do sleep 0.01; done\n")
	if err := os.WriteFile(filepath.Join(repo.Root, ".git/hooks/pre-commit"), hook, 0700); err != nil {
		t.Fatal(err)
	}
	stat := gitrepository.Request{Method: "git.stat", Repository: repo.Token, Root: repo.Root, Path: "file"}
	for range 4093 {
		result := remote.Execute(context.Background(), stat, nil, func(gitrepository.Event) error { return nil })
		if result.ExitCode != 0 {
			t.Fatal(result)
		}
	}
	lease := gitLease(t, g, repo, "viewer")
	request := git.Request{Owner: "viewer", ID: "commit-across-rollover", Lease: lease, Request: gitrepository.Request{Method: "git.run", Repository: repo.Token, Root: repo.Root, Arguments: []string{"commit", "-m", "one"}, TimeoutMS: 10000, StdoutLimit: 4096, StderrLimit: 4096}}
	if _, code := gitCall(g, "git.command.start", request); code != "" {
		t.Fatal(code)
	}
	deadline := time.Now().Add(5 * time.Second)
	for {
		if _, err := os.Stat(filepath.Join(repo.Root, ".git/hook-runs")); err == nil {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("commit hook did not start")
		}
		time.Sleep(time.Millisecond)
	}
	for range 2 {
		result := remote.Execute(context.Background(), stat, nil, func(gitrepository.Event) error { return nil })
		if result.ExitCode != 0 {
			t.Fatal(result)
		}
	}
	remote.mu.Lock()
	revision := remote.revision
	remote.mu.Unlock()
	if revision != 2 {
		t.Fatal("transport did not renew", revision)
	}
	if err := os.WriteFile(filepath.Join(repo.Root, ".git/release-commit"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	status := gitWait(t, g, request)
	if status.Result.ExitCode != 0 || !status.DidStart || !status.Dispatched {
		t.Fatal(status)
	}
	if _, code := gitCall(g, "git.command.start", request); code != "" {
		t.Fatal(code)
	}
	runs, err := os.ReadFile(filepath.Join(repo.Root, ".git/hook-runs"))
	if err != nil || strings.Count(string(runs), "run\n") != 1 {
		t.Fatal("accepted commit replayed", string(runs), err)
	}
	count, err := exec.Command("git", "-C", repo.Root, "rev-list", "--count", "HEAD").Output()
	if err != nil || strings.TrimSpace(string(count)) != "1" {
		t.Fatal("wrong commit count", string(count), err)
	}
}
