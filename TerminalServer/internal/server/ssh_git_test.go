package server

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sync"
	"testing"
	"time"

	"ibudo-remote/gitrepository"
	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/git"
)

func TestSSHGitCloseReleasesTransportState(t *testing.T) {
	t.Parallel()
	_, remote, repo := sshGitFixture(t)
	remote.Close()
	remote.Close()
	remote.mu.Lock()
	retained := remote.client != nil || remote.start != nil || len(remote.retired) != 0
	remote.mu.Unlock()
	if retained {
		t.Fatal("closed Git service retains transport state")
	}
	// Receipts and lease release still use the owner's stable binding.
	if !remote.ValidateBinding(repo.Token, repo.Root) {
		t.Fatal("close lost repository binding")
	}
	if _, _, err := remote.connection(); !errors.Is(err, sshclient.ErrClosed) {
		t.Fatalf("closed service reconnected: %v", err)
	}
}

func TestSSHGitAliasesSurviveTransportRollAndCapNewRoots(t *testing.T) {
	t.Parallel()
	_, remote, repo := sshGitFixture(t)
	remote.mu.Lock()
	for i := len(remote.bindings); i < gitrepository.MaximumBindings; i++ {
		remote.bindings[fmt.Sprintf("filler-%d", i)] = sshGitBinding{"helper", fmt.Sprintf("/unused/%d", i), remote.revision}
	}
	remote.client.Close()
	remote.mu.Unlock()
	if _, _, err := remote.connection(); err != nil {
		t.Fatal(err)
	}
	discover := func(cwd string) gitrepository.Result {
		return remote.Execute(context.Background(), gitrepository.Request{Method: "git.discover", CWD: cwd}, nil, func(gitrepository.Event) error { return nil })
	}
	newRoot := t.TempDir()
	if output, err := exec.Command("git", "-C", newRoot, "init").CombinedOutput(); err != nil {
		t.Fatal(string(output), err)
	}
	if result := discover(newRoot); result.Code != "too_large" {
		t.Fatalf("new root at capacity: %+v", result)
	}
	// An alias from the retired transport still serves its open pane.
	run := gitrepository.Request{Method: "git.run", Repository: repo.Token, Root: repo.Root, Arguments: []string{"status"}, TimeoutMS: 5000, StdoutLimit: 4096, StderrLimit: 4096}
	if result := remote.Execute(context.Background(), run, nil, func(gitrepository.Event) error { return nil }); result.ExitCode != 0 {
		t.Fatalf("retired-revision alias: %+v", result)
	}
	if result := discover(repo.Root); result.ExitCode != 0 || len(result.Repositories) != 1 || result.Repositories[0].Token != repo.Token {
		t.Fatalf("rediscovery at capacity: %+v", result)
	}
	if len(remote.bindings) != gitrepository.MaximumBindings {
		t.Fatalf("bindings=%d", len(remote.bindings))
	}
}

func TestSSHGitCloseDuringConnectionStart(t *testing.T) {
	t.Parallel()
	entered, finish := make(chan struct{}), make(chan struct{})
	remote := &sshRemoteGit{start: func() (*sshclient.Client, error) {
		close(entered)
		<-finish
		return nil, errors.New("start interrupted")
	}}
	done := make(chan error, 1)
	go func() { _, _, err := remote.connection(); done <- err }()
	<-entered
	remote.Close()
	close(finish)
	if err := <-done; !errors.Is(err, sshclient.ErrClosed) {
		t.Fatalf("start survived close: %v", err)
	}
	if remote.start != nil || remote.client != nil {
		t.Fatal("interrupted start retained transport state")
	}
}

func sshGitFixture(t *testing.T) (*git.Service, *sshRemoteGit, gitrepository.Repository) {
	t.Helper()
	catalogRoot := "../../../Ibudo/remote-helpers"
	catalog, err := sshclient.LoadCatalog(catalogRoot)
	if err != nil {
		t.Fatal(err)
	}
	artifact, err := catalog.Select(runtime.GOOS + "-" + runtime.GOARCH)
	if err != nil {
		t.Skip(err)
	}
	executable, err := filepath.Abs(filepath.Join(catalogRoot, artifact.Path))
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	home := t.TempDir()
	remote := &sshRemoteGit{bindings: map[string]sshGitBinding{}, contexts: map[string]sshGitContext{}}
	remote.start = func() (*sshclient.Client, error) {
		cmd := exec.Command(executable, "serve", "--stdio", "--transport", "git")
		cmd.Env = []string{"HOME=" + home, "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LANG=en_US.UTF-8"}
		process, err := startSSHHelperCommand(ctx, cmd)
		if err != nil {
			return nil, err
		}
		return sshclient.Connect(ctx, process, sshclient.Git, artifact)
	}
	t.Cleanup(remote.Close)
	root := t.TempDir()
	root, _ = filepath.EvalSymlinks(root)
	if output, err := exec.Command("git", "init", root).CombinedOutput(); err != nil {
		t.Fatal(string(output), err)
	}
	result := remote.Execute(ctx, gitrepository.Request{Method: "git.discover", CWD: root}, nil, func(gitrepository.Event) error { return nil })
	if result.ExitCode != 0 || len(result.Repositories) != 1 {
		t.Fatalf("discovery failed: %+v", result)
	}
	g := git.NewRemote(remote)
	return g, remote, result.Repositories[0]
}

func TestSSHGitJobsRetainMutationReceiptAndRenewRepositoryBinding(t *testing.T) {
	t.Parallel()
	g, remote, repo := sshGitFixture(t)
	if err := os.WriteFile(filepath.Join(repo.Root, "file"), []byte("content"), 0600); err != nil {
		t.Fatal(err)
	}
	lease := gitLease(t, g, repo, "viewer")
	request := git.Request{Owner: "viewer", ID: "accepted-stage", Lease: lease, Request: gitrepository.Request{Method: "git.run", Repository: repo.Token, Root: repo.Root, Arguments: []string{"add", "--", "file"}, TimeoutMS: 5000, StderrLimit: 1024}}
	// Losing a start acknowledgement does not lose or replay the accepted job.
	if _, code := gitCall(g, "git.command.start", request); code != "" {
		t.Fatal(code)
	}
	status := gitWait(t, g, request)
	if status.Result.ExitCode != 0 || !status.DidStart || !status.Dispatched {
		t.Fatal(status)
	}
	if _, code := gitCall(g, "git.command.start", request); code != "" {
		t.Fatal(code)
	}
	count, _, _ := g.Counts()
	if count != 1 {
		t.Fatal("replayed mutation")
	}
	remote.mu.Lock()
	remote.client.Close()
	remote.mu.Unlock()
	// The owner's stable repository token survives lazy transport replacement.
	result := remote.Execute(context.Background(), gitrepository.Request{Method: "git.stat", Repository: repo.Token, Root: repo.Root, Path: "file"}, nil, func(gitrepository.Event) error { return nil })
	if result.ExitCode != 0 || result.Kind != "file" {
		t.Fatalf("binding renewal failed: %+v", result)
	}
	if !remote.ValidateBinding(repo.Token, repo.Root) {
		t.Fatal("stable binding lost")
	}
	remote.Close()
	if after := gitWait(t, g, request); after.Result.ExitCode != 0 {
		t.Fatal("completed receipt lost after helper close")
	}
}

func TestSSHGitActiveJobOutlivesViewerLeaseIdle(t *testing.T) {
	t.Parallel()
	g, _, repo := sshGitFixture(t)
	g.LeaseIdle = 40 * time.Millisecond
	if err := os.WriteFile(filepath.Join(repo.Root, "file"), []byte("content"), 0600); err != nil {
		t.Fatal(err)
	}
	hook := filepath.Join(repo.Root, ".git/hooks/pre-commit")
	if err := os.WriteFile(hook, []byte("#!/bin/sh\nsleep 0.25\n"), 0700); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{{"config", "user.email", "test@example.invalid"}, {"config", "user.name", "Test"}, {"add", "file"}} {
		if output, err := exec.Command("git", append([]string{"-C", repo.Root}, args...)...).CombinedOutput(); err != nil {
			t.Fatal(string(output), err)
		}
	}
	lease := gitLease(t, g, repo, "gone-viewer")
	request := git.Request{Owner: "gone-viewer", ID: "commit", Lease: lease, Request: gitrepository.Request{Method: "git.run", Repository: repo.Token, Root: repo.Root, Arguments: []string{"commit", "-m", "test"}, TimeoutMS: 5000, StdoutLimit: 4096, StderrLimit: 4096}}
	if _, code := gitCall(g, "git.command.start", request); code != "" {
		t.Fatal(code)
	}
	status := gitWait(t, g, request)
	if status.Result.ExitCode != 0 || status.Result.Cancelled {
		t.Fatalf("viewer idle canceled accepted job: %+v", status.Result)
	}
}

func TestSSHGitRejectsWrongHelperSession(t *testing.T) {
	t.Parallel()
	snapshot := testSSHConnectionSnapshot()
	snapshot.State = sshConnected
	c := &sshConnection{snapshot: snapshot, gitSessionID: "current", git: git.New()}
	defer c.git.Executor.Close()
	h := &hostServices{owner: &server{sshConnections: map[string]*sshConnection{snapshot.Resource.ConnectionID: c}}}
	payload, _ := json.Marshal(map[string]any{"connectionID": snapshot.Resource.ConnectionID, "generation": snapshot.Resource.Generation, "sessionID": "old", "operation": git.Request{Owner: "viewer", ID: "job"}})
	if _, code := h.executeSSHGit(context.Background(), "ssh.git.command.status", payload); code != "stale_generation" {
		t.Fatal(code)
	}
}

func TestSSHGitCapabilitiesUseLazyGitChannel(t *testing.T) {
	t.Parallel()
	git, remote, _ := sshGitFixture(t)
	snapshot := testSSHConnectionSnapshot()
	snapshot.State = sshConnected
	snapshot.Helper = &sshHelperSnapshot{State: "ready", SessionID: "current", Capabilities: []sshclient.Capability{"control", "filesystem.transport", "remote_tool.ingress"}}
	c := &sshConnection{snapshot: snapshot, gitSessionID: "current", git: git}
	s := &server{sshConnections: map[string]*sshConnection{snapshot.Resource.ConnectionID: c}}
	h := &hostServices{owner: s}
	payload := func(generation, session string) json.RawMessage {
		value, _ := json.Marshal(map[string]any{"connectionID": snapshot.Resource.ConnectionID, "generation": generation, "sessionID": session, "operation": struct{}{}})
		return value
	}
	for _, request := range []json.RawMessage{payload("old", "current"), payload(snapshot.Resource.Generation, "old")} {
		if _, code := h.executeSSHGit(context.Background(), "ssh.git.capabilities", request); code != "stale_generation" {
			t.Fatalf("stale capability query: %q", code)
		}
	}
	remote.client.Close()
	starts := 0
	start := remote.start
	remote.start = func() (*sshclient.Client, error) {
		starts++
		return start()
	}
	request := payload(snapshot.Resource.Generation, "current")
	result, code := h.executeSSHGit(context.Background(), "ssh.git.capabilities", request)
	if code != "" || starts != 1 {
		t.Fatalf("lazy Git handshake: starts=%d, code=%q", starts, code)
	}
	capabilities := result.(sshGitCapabilities).Capabilities
	found := false
	for _, capability := range capabilities {
		found = found || capability == "github.http"
	}
	if !found {
		t.Fatalf("Git channel did not expose GitHub support: %v", capabilities)
	}
	jobs, leases, _ := git.Counts()
	if jobs != 0 || leases != 0 {
		t.Fatal("capability query dispatched work")
	}
	remote.client.Close()
	remote.start = func() (*sshclient.Client, error) {
		client, err := start()
		s.mu.Lock()
		c.snapshot.Helper = &sshHelperSnapshot{State: "ready", SessionID: "replacement"}
		s.mu.Unlock()
		return client, err
	}
	if _, code := h.executeSSHGit(context.Background(), "ssh.git.capabilities", request); code != "stale_generation" {
		t.Fatalf("replaced helper capability query: %q", code)
	}
}

func TestSSHGitQueuesMoreThanEightConcurrentReads(t *testing.T) {
	t.Parallel()
	_, remote, repo := sshGitFixture(t)
	content := make([]byte, 24*gitrepository.ChunkBytes)
	for i := range content {
		content[i] = byte('a' + (i % 26))
	}
	if err := os.WriteFile(filepath.Join(repo.Root, "large.txt"), content, 0600); err != nil {
		t.Fatal(err)
	}
	const concurrent = 24
	var wg sync.WaitGroup
	errs := make(chan error, concurrent)
	for i := 0; i < concurrent; i++ {
		wg.Add(1)
		go func(chunk int) {
			defer wg.Done()
			offset := int64(chunk * gitrepository.ChunkBytes)
			req := gitrepository.Request{
				Method: "git.read", Repository: repo.Token, Root: repo.Root,
				Path: "large.txt", Offset: offset, MaxBytes: gitrepository.ChunkBytes,
			}
			result := remote.Execute(context.Background(), req, nil, func(gitrepository.Event) error { return nil })
			if result.ExitCode != 0 || len(result.Data) != gitrepository.ChunkBytes {
				errs <- fmt.Errorf("chunk %d: exit=%d code=%q bytes=%d", chunk, result.ExitCode, result.Code, len(result.Data))
			}
		}(i)
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		t.Fatal(err)
	}
}
