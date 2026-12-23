package git

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"ibudo-remote/gitrepository"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

func gitFixture(t *testing.T) (*Service, gitrepository.Repository) {
	t.Helper()
	root := t.TempDir()
	if output, err := exec.Command("git", "init", root).CombinedOutput(); err != nil {
		t.Fatalf("init: %s %v", output, err)
	}
	root, _ = filepath.EvalSymlinks(root)
	g := New()
	t.Cleanup(g.Executor.Close)
	result := g.Executor.Execute(context.Background(), gitrepository.Request{Method: "git.discover", CWD: root}, nil, func(gitrepository.Event) error { return nil })
	if len(result.Repositories) != 1 {
		t.Fatalf("discover: %+v", result)
	}
	return g, result.Repositories[0]
}
func TestLocalGitReadsSkipRepositoryCommands(t *testing.T) {
	t.Parallel()
	if runtime.GOOS != "darwin" {
		t.Skip("macOS Git read sandbox")
	}
	host, repo := gitFixture(t)
	run := func(args ...string) {
		t.Helper()
		if output, err := exec.Command("git", append([]string{"-C", repo.Root}, args...)...).CombinedOutput(); err != nil {
			t.Fatalf("git fixture: %v: %s", err, output)
		}
	}
	write := func(path, text string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(repo.Root, path), []byte(text), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write("tracked.txt", "initial\n")
	run("add", "tracked.txt")
	run("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "core.hooksPath=/dev/null", "commit", "--no-gpg-sign", "-m", "fixture")
	write(".gitattributes", "tracked.txt filter=fixture diff=fixture\n")
	run("config", "filter.fixture.clean", "/usr/bin/tee .clean-marker")
	run("config", "filter.fixture.required", "true")
	run("config", "diff.fixture.textconv", "/usr/bin/touch .textconv-marker")
	write("tracked.txt", "changed\n")

	for _, read := range []struct {
		args []string
		want []byte
	}{
		{[]string{"status", "--porcelain=v2"}, []byte("tracked.txt")},
		{[]string{"diff", "--", "tracked.txt"}, []byte("+changed")},
	} {
		var stdout, stderr bytes.Buffer
		result := host.Executor.Execute(context.Background(), gitrepository.Request{
			Method: "git.run", Repository: repo.Token, Root: repo.Root, Arguments: read.args,
			TimeoutMS: 5000, StdoutLimit: 16384, StderrLimit: 4096,
		}, nil, func(event gitrepository.Event) error {
			switch event.Kind {
			case "stdout":
				stdout.Write(event.Data)
			case "stderr":
				stderr.Write(event.Data)
			}
			return nil
		})
		if result.ExitCode != 0 || !bytes.Contains(stdout.Bytes(), read.want) {
			t.Fatalf("%v: %+v stdout=%q stderr=%q", read.args, result, stdout.String(), stderr.String())
		}
	}
	for _, marker := range []string{".clean-marker", ".textconv-marker"} {
		if _, err := os.Stat(filepath.Join(repo.Root, marker)); !os.IsNotExist(err) {
			t.Fatalf("expected %s to be absent, stat error: %v", marker, err)
		}
	}
}

func gitCall(g *Service, method string, r Request) (any, string) {
	data, _ := json.Marshal(r)
	return g.Execute(context.Background(), method, data, false)
}
func gitLease(t *testing.T, g *Service, repo gitrepository.Repository, owner string) string {
	t.Helper()
	value, code := gitCall(g, "git.lease.acquire", Request{Owner: owner, Repository: repo.Token, Root: repo.Root, OperationID: "workflow"})
	if code != "" {
		t.Fatal(code)
	}
	data, _ := json.Marshal(value)
	var decoded struct{ Lease string }
	_ = json.Unmarshal(data, &decoded)
	return decoded.Lease
}
func gitWait(t *testing.T, g *Service, r Request) Status {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		value, code := gitCall(g, "git.command.status", Request{Owner: r.Owner, ID: r.ID, Repository: r.Request.Repository, Root: r.Request.Root})
		if code != "" {
			t.Fatal(code)
		}
		status := value.(Status)
		if status.State == "completed" {
			return status
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("command did not finish")
	return Status{}
}
func TestHostGitLeaseAndLostReply(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	_ = os.WriteFile(filepath.Join(repo.Root, "file"), []byte("content"), 0600)
	request := Request{Owner: "viewer-a", ID: "stage", Request: gitrepository.Request{Method: "git.run", Repository: repo.Token, Root: repo.Root, Arguments: []string{"add", "--", "file"}, TimeoutMS: 5000, StderrLimit: 1024}}
	if _, code := gitCall(g, "git.command.start", request); code != "lease_lost" {
		t.Fatal(code)
	}
	request.Lease = gitLease(t, g, repo, request.Owner)
	if retried := gitLease(t, g, repo, request.Owner); retried != request.Lease {
		t.Fatal("lost acquire reply was not retryable")
	}
	for _, other := range []Request{{Owner: "viewer-b", OperationID: "workflow"}, {Owner: request.Owner, OperationID: "other"}} {
		other.Repository, other.Root = repo.Token, repo.Root
		if _, code := gitCall(g, "git.lease.acquire", other); code != "busy" {
			t.Fatal(code)
		}
	}
	if _, code := gitCall(g, "git.command.start", request); code != "" {
		t.Fatal(code)
	}
	status := gitWait(t, g, request)
	if !status.DidStart || status.Result.ExitCode != 0 {
		t.Fatalf("%+v", status)
	}
	// A lost reply is queried by ID. Reusing it cannot run another command.
	request.Request.Arguments = []string{"reset", "--", "file"}
	if _, code := gitCall(g, "git.command.start", request); code != "operation_exists" {
		t.Fatal(code)
	}
	output, err := exec.Command("git", "-C", repo.Root, "diff", "--cached", "--name-only").Output()
	if err != nil || string(output) != "file\n" {
		t.Fatalf("index changed: %s %v", output, err)
	}
	if _, code := gitCall(g, "git.command.status", Request{Owner: "viewer-b", ID: request.ID, Repository: repo.Token, Root: repo.Root}); code != "unknown_operation" {
		t.Fatal(code)
	}
}
func TestHostGitInputCompletenessAndPages(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	lease := gitLease(t, g, repo, "viewer")
	r := Request{Owner: "viewer", ID: "hash", Lease: lease, Request: gitrepository.Request{Method: "git.run", Repository: repo.Token, Root: repo.Root, Arguments: []string{"hash-object", "--stdin"}, InputBytes: 3, TimeoutMS: 5000, StdoutLimit: 1024}}
	if _, code := gitCall(g, "git.command.start", r); code != "incomplete_input" {
		t.Fatal(code)
	}
	input := Request{Owner: r.Owner, ID: r.ID, Repository: repo.Token, Root: repo.Root, Data: []byte("abc")}
	if _, code := gitCall(g, "git.command.input", input); code != "" {
		t.Fatal(code)
	}
	if _, code := gitCall(g, "git.command.input", input); code != "invalid_request" {
		t.Fatal(code)
	}
	if _, code := gitCall(g, "git.command.start", r); code != "" {
		t.Fatal(code)
	}
	status := gitWait(t, g, r)
	if status.Result.ExitCode != 0 || status.StdoutBytes != 41 {
		t.Fatalf("%+v", status)
	}
	input.Stream = "stdout"
	input.Data = nil
	first, code := gitCall(g, "git.command.page", input)
	if code != "" {
		t.Fatal(code)
	}
	again, code := gitCall(g, "git.command.page", input)
	if code != "" {
		t.Fatal(code)
	}
	a, _ := json.Marshal(first)
	b, _ := json.Marshal(again)
	if string(a) != string(b) {
		t.Fatal("pages are mutable")
	}
	input.ID = "oversize"
	input.Data = make([]byte, gitrepository.ChunkBytes+1)
	if _, code := gitCall(g, "git.command.input", input); code != "invalid_request" {
		t.Fatal(code)
	}
}
func TestHostGitRevokedLeaseRetainsActiveExclusion(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	token := gitLease(t, g, repo, "viewer")
	g.mu.Lock()
	lease := g.leases[repo.Root]
	lease.active = 1
	g.mu.Unlock()
	if _, code := gitCall(g, "git.lease.release", Request{Owner: "viewer", Repository: repo.Token, Root: repo.Root, Lease: token}); code != "" {
		t.Fatal(code)
	}
	if _, code := gitCall(g, "git.lease.acquire", Request{Owner: "other", OperationID: "next", Repository: repo.Token, Root: repo.Root}); code != "busy" {
		t.Fatal(code)
	}
	if _, code := gitCall(g, "git.lease.renew", Request{Owner: "viewer", Repository: repo.Token, Root: repo.Root, Lease: token}); code != "lease_lost" {
		t.Fatal(code)
	}
	g.mu.Lock()
	lease.active = 0
	lease.touched = time.Now().Add(-gitLeaseIdle - time.Second)
	g.cleanLocked()
	g.mu.Unlock()
	_ = gitLease(t, g, repo, "other")
}
func TestHostGitWatchLinkedWorktreeRoots(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	cmd := exec.Command("git", "-C", repo.Root, "-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "initial")
	if output, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("commit: %s %v", output, err)
	}
	linked := filepath.Join(t.TempDir(), "linked")
	if output, err := exec.Command("git", "-C", repo.Root, "worktree", "add", "-b", "linked", linked).CombinedOutput(); err != nil {
		t.Fatalf("worktree: %s %v", output, err)
	}
	discovered := g.Executor.Execute(context.Background(), gitrepository.Request{Method: "git.discover", CWD: linked}, nil, func(gitrepository.Event) error { return nil })
	bound := discovered.Repositories[0]
	layout, code := g.watchLayout(context.Background(), bound.Token, bound.Root, watchScopeAll)
	roots := layout.roots
	// The linked git directory sits inside the common one, so one stream covers both.
	if code != "" || len(roots) != 2 || roots[1] != filepath.Join(repo.Root, ".git") {
		t.Fatalf("roots: %v %s", roots, code)
	}

	first, code := g.watch(context.Background(), Request{Repository: bound.Token, Root: bound.Root})
	if code != "" {
		t.Fatal(code)
	}
	if output, err := exec.Command("git", "-C", repo.Root, "branch", "shared-ref-change").CombinedOutput(); err != nil {
		t.Fatalf("branch: %s %v", output, err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	next, code := g.watch(ctx, Request{Repository: bound.Token, Root: bound.Root, After: first.(hostGitWatchResult).After})
	if code != "" || !next.(hostGitWatchResult).Changed {
		t.Fatalf("shared ref change missed: %v %s", next, code)
	}
}

func TestHostGitAcknowledgedReadsDoNotExhaustCommandCapacity(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	for index := 0; index < 3; index++ {
		r := Request{Owner: "viewer", ID: fmt.Sprint(index), Request: gitrepository.Request{Method: "git.stat", Repository: repo.Token, Root: repo.Root, Path: "absent"}}
		if _, code := gitCall(g, "git.command.start", r); code != "" {
			t.Fatal(index, code)
		}
		before := gitWait(t, g, r)
		reference := Request{Owner: r.Owner, ID: r.ID, Repository: repo.Token, Root: repo.Root}
		if _, code := gitCall(g, "git.command.ack", reference); code != "" {
			t.Fatal(code)
		}
		value, code := gitCall(g, "git.command.status", reference)
		if code != "" || value.(Status).Result.Kind != before.Result.Kind {
			t.Fatal("ack changed outcome")
		}
		r.Request.Path = "other"
		if _, code := gitCall(g, "git.command.start", r); code != "operation_exists" {
			t.Fatal(code)
		}
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	for _, job := range g.jobs {
		if job.reserved != 0 || len(job.stdout)+len(job.stderr)+len(job.data) != 0 {
			t.Fatal("ack retained body buffers")
		}
	}
	if g.bytesLocked() == 0 {
		t.Fatal("acknowledged receipt metadata is missing from capacity accounting")
	}
}

func TestHostGitReadShapesAndMutationLeaseBoundary(t *testing.T) {
	t.Parallel()
	for _, args := range [][]string{{"stash", "list", "-z"}, {"stash", "show", "-p"}, {"symbolic-ref", "--quiet", "--short", "HEAD"}, {"symbolic-ref", "-q", "refs/remotes/origin/HEAD"}, {"merge-base", "refs/heads/main", "HEAD"}, {"hash-object", "-t", "tree", "/dev/null"}} {
		if gitRequiresLease(gitrepository.Request{Method: "git.run", Arguments: args}) {
			t.Fatalf("read needs lease: %v", args)
		}
	}
	for _, args := range [][]string{{"hash-object", "-w", "--stdin"}, {"stash", "pop"}, {"symbolic-ref", "HEAD", "refs/heads/main"}, {"remote", "add", "origin", "url"}} {
		if !gitRequiresLease(gitrepository.Request{Method: "git.run", Arguments: args}) {
			t.Fatalf("mutation missing lease: %v", args)
		}
	}
}
func TestHostGitNetworkVariantsNeedALeaseExceptReadbacks(t *testing.T) {
	t.Parallel()
	for _, args := range [][]string{{"ls-remote", "--symref", "--", "origin", "HEAD"}, {"ls-remote", "--", "origin", "refs/heads/feature"}} {
		if gitRequiresLease(gitrepository.Request{Method: "git.run", Arguments: args}) {
			t.Fatalf("readback needs lease: %v", args)
		}
	}
	for _, args := range [][]string{
		{"fetch", "--prune", "--", "origin"},
		{"fetch", "--all"},
		{"pull", "--no-edit", "--no-rebase", "origin", "refs/heads/main"},
		{"pull", "--rebase", "origin", "refs/heads/main"},
		{"push", "--porcelain", "--delete", "--force-with-lease=refs/heads/feature:" + strings.Repeat("a", 40), "--", "origin", "refs/heads/feature"},
	} {
		if !gitRequiresLease(gitrepository.Request{Method: "git.run", Arguments: args}) {
			t.Fatalf("network mutation missing lease: %v", args)
		}
	}
}

// startBlockedCommit starts a commit whose hook waits for the returned file, then
// lets several idle periods pass without renewing the lease.
func startBlockedCommit(t *testing.T, g *Service, repo gitrepository.Repository) (Request, string) {
	t.Helper()
	g.LeaseIdle = 100 * time.Millisecond
	for _, setting := range [][2]string{{"user.name", "Test"}, {"user.email", "test@example.com"}} {
		if err := exec.Command("git", "-C", repo.Root, "config", setting[0], setting[1]).Run(); err != nil {
			t.Fatal(err)
		}
	}
	finish := filepath.Join(t.TempDir(), "finish")
	hook := "#!/bin/sh\nwhile [ ! -f '" + finish + "' ]; do sleep 0.01; done\n"
	if err := os.WriteFile(filepath.Join(repo.Root, ".git", "hooks", "pre-commit"), []byte(hook), 0700); err != nil {
		t.Fatal(err)
	}
	r := Request{Owner: "viewer", ID: "slow", Lease: gitLease(t, g, repo, "viewer"), Request: gitrepository.Request{Method: "git.run", Repository: repo.Token, Root: repo.Root, Arguments: []string{"commit", "--allow-empty", "-m", "slow"}, TimeoutMS: 8000, StderrLimit: 1024}}
	if _, code := gitCall(g, "git.command.start", r); code != "" {
		t.Fatal(code)
	}
	time.Sleep(3 * g.LeaseIdle)
	if _, code := gitCall(g, "git.lease.acquire", Request{Owner: "next-viewer", OperationID: "next", Repository: repo.Token, Root: repo.Root}); code != "busy" {
		t.Fatalf("running command lost its lease: %q", code)
	}
	return r, finish
}

// gitAwaitFree waits for the idle limit to free a repository with no running command.
func gitAwaitFree(t *testing.T, g *Service) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		if _, leases, _ := g.Counts(); leases == 0 {
			return
		}
		if time.Now().After(deadline) {
			t.Fatal("idle lease did not expire")
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func TestHostGitRunningCommandOutlivesIdleLease(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	r, finish := startBlockedCommit(t, g, repo)
	if err := os.WriteFile(finish, nil, 0600); err != nil {
		t.Fatal(err)
	}
	status := gitWait(t, g, r)
	if status.Result.ExitCode != 0 || status.Result.Cancelled {
		t.Fatalf("command after viewer left: %+v", status.Result)
	}
	gitAwaitFree(t, g)
}

func TestHostGitReleaseLetsRunningCommandFinish(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	r, finish := startBlockedCommit(t, g, repo)
	if _, code := gitCall(g, "git.lease.release", Request{Owner: r.Owner, Repository: repo.Token, Root: repo.Root, Lease: r.Lease}); code != "" {
		t.Fatal(code)
	}
	if _, code := gitCall(g, "git.lease.acquire", Request{Owner: "next-viewer", OperationID: "next", Repository: repo.Token, Root: repo.Root}); code != "busy" {
		t.Fatalf("released while its command runs: %q", code)
	}
	late := r
	late.ID = "late"
	if _, code := gitCall(g, "git.command.start", late); code != "lease_lost" {
		t.Fatalf("start after release: %q", code)
	}
	if err := os.WriteFile(finish, nil, 0600); err != nil {
		t.Fatal(err)
	}
	if status := gitWait(t, g, r); status.Result.ExitCode != 0 || status.Result.Cancelled {
		t.Fatalf("command after release: %+v", status.Result)
	}
	_ = gitLease(t, g, repo, "next-viewer")
}

func TestHostGitCancelStopsCommandPastIdleLease(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	r, _ := startBlockedCommit(t, g, repo)
	if _, code := gitCall(g, "git.command.cancel", Request{Owner: r.Owner, ID: r.ID, Repository: repo.Token, Root: repo.Root}); code != "" {
		t.Fatal(code)
	}
	if status := gitWait(t, g, r); !status.Result.Cancelled {
		t.Fatalf("command not cancelled: %+v", status.Result)
	}
	gitAwaitFree(t, g)
}

func TestHostGitIdleLeaseWithoutCommandExpires(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	g.LeaseIdle = 20 * time.Millisecond
	_ = gitLease(t, g, repo, "gone-viewer")
	gitAwaitFree(t, g)
}

func TestHostGitStashUntrackedFingerprintNeedsNoMutationLease(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	if err := os.WriteFile(filepath.Join(repo.Root, "untracked.txt"), []byte("untracked\n"), 0600); err != nil {
		t.Fatal(err)
	}
	r := Request{Owner: "viewer", ID: "stash-preflight", Request: gitrepository.Request{Method: "git.run", Repository: repo.Token, Root: repo.Root, Arguments: []string{"hash-object", "--no-filters", "--", "untracked.txt"}, TimeoutMS: 5000, StdoutLimit: 4096, StderrLimit: 4096}}
	if _, code := gitCall(g, "git.command.start", r); code != "" {
		t.Fatalf("read-only stash preflight refused: %s", code)
	}
	status := gitWait(t, g, r)
	if status.Result.ExitCode != 0 || status.StdoutBytes != 41 {
		t.Fatalf("fingerprint: %+v", status)
	}
	r.ID = "write-object"
	r.Request.Arguments = []string{"hash-object", "-w", "--no-filters", "--", "untracked.txt"}
	if _, code := gitCall(g, "git.command.start", r); code != "lease_lost" {
		t.Fatalf("object write bypassed lease: %s", code)
	}
}

func TestHostGitLocalBranchActionsRequireALease(t *testing.T) {
	t.Parallel()
	for _, args := range [][]string{
		{"merge", "--ff-only", "refs/remotes/origin/topic"},
		{"fetch", ".", "refs/remotes/origin/topic:refs/heads/topic"},
		{"branch", "--set-upstream-to=refs/remotes/origin/topic", "--", "topic"},
		{"branch", "--unset-upstream", "--", "topic"},
	} {
		if !gitRequiresLease(gitrepository.Request{Method: "git.run", Arguments: args}) {
			t.Fatalf("local branch action missing lease: %v", args)
		}
	}
}
