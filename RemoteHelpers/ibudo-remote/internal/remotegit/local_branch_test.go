package remotegit

import (
	"context"
	"os/exec"
	"strings"
	"testing"
)

// The local branch actions (fast-forward, set/unset upstream) forward these exact argv shapes.
func TestLocalBranchActionShapesAreAcceptedAndRun(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	git(t, root, "init", "-b", "main")
	commit := []string{"-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m"}
	git(t, root, append(commit, "one")...)
	git(t, root, "remote", "add", "origin", "https://example.invalid/repository.git")
	git(t, root, "branch", "topic")
	git(t, root, "branch", "other")
	git(t, root, append(commit, "two")...)
	two, err := exec.Command("git", "-C", root, "rev-parse", "HEAD").Output()
	if err != nil {
		t.Fatal(err)
	}
	oid := strings.TrimSpace(string(two))
	git(t, root, "update-ref", "refs/remotes/origin/topic", oid)
	service := newTestService()
	binding := service.discover(context.Background(), root).Repositories[0]

	run := func(args ...string) {
		t.Helper()
		if !validArguments(args) {
			t.Fatal("local branch action refused", args)
		}
		result := service.Execute(context.Background(), Request{Method: "git.run", Repository: binding.Token, Root: root, Arguments: args, TimeoutMS: 5000, StdoutLimit: 1024, StderrLimit: 1024}, nil, func(Event) error { return nil })
		if !result.DidStart || result.ExitCode != 0 {
			t.Fatal(args, result)
		}
	}
	run("branch", "--set-upstream-to=refs/remotes/origin/topic", "--", "topic")
	// A non-current branch moves with `fetch .`; the current one with `merge --ff-only`.
	run("fetch", ".", "refs/remotes/origin/topic:refs/heads/other")
	git(t, root, "switch", "topic")
	run("merge", "--ff-only", "refs/remotes/origin/topic")
	run("branch", "--unset-upstream", "--", "topic")
	heads, err := exec.Command("git", "-C", root, "rev-parse", "HEAD", "refs/heads/other").Output()
	if got := strings.Fields(string(heads)); err != nil || len(got) != 2 || got[0] != oid || got[1] != oid {
		t.Fatalf("fast-forward did not land: %s %v", heads, err)
	}
	if out, _ := exec.Command("git", "-C", root, "for-each-ref", "--format=%(upstream)", "refs/heads/topic").Output(); strings.TrimSpace(string(out)) != "" {
		t.Fatalf("upstream still set: %s", out)
	}
}
