package remotegit

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"testing"
	"time"
)

func fixture(t *testing.T) string {
	t.Helper()
	// The service canonicalises roots, and macOS temp dirs sit behind the /var -> /private/var link.
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	return root
}

func git(t *testing.T, root string, args ...string) {
	t.Helper()
	command := exec.Command("git", append([]string{"-C", root}, args...)...)
	if output, err := command.CombinedOutput(); err != nil {
		t.Fatalf("git fixture: %v: %s", err, output)
	}
}

func TestReadCommandForms(t *testing.T) {
	t.Parallel()
	reads := [][]string{
		{"remote"}, {"remote", "-v"}, {"remote", "get-url", "origin"},
		{"remote", "get-url", "--", "origin"}, {"ls-remote", "--get-url", "--", "origin"},
		{"check-attr", "-z", "conflict-marker-size", "--", "file"},
		{"stash", "list"}, {"stash", "show", "-p"}, {"--literal-pathspecs", "status"},
		{"symbolic-ref", "-q", "HEAD"}, {"config", "--get", "remote.origin.gh-resolved"},
		{"hash-object", "--no-filters", "--", "-w"},
	}
	unrestricted := [][]string{
		{"commit"}, {"--literal-pathspecs", "add", "--", "file"}, {"checkout", "main"},
		{"fetch"}, {"push"}, {"remote", "add", "origin", "url"}, {"remote", "-v", "add", "origin", "url"},
		{"remote", "get-url"}, {"remote", "get-url", "origin", "extra"},
		{"stash", "push"}, {"stash", "pop"}, {"stash", "apply"}, {"stash", "drop"},
		{"ls-remote", "--", "origin", "HEAD"}, {"symbolic-ref", "HEAD", "refs/heads/main"},
		{"config", "core.bare", "true"}, {"hash-object", "-w", "--stdin"},
	}
	for _, args := range reads {
		if !readsWithoutTransport(args) {
			t.Errorf("read was unrestricted: %q", args)
		}
	}
	for _, args := range unrestricted {
		if readsWithoutTransport(args) {
			t.Errorf("command was restricted: %q", args)
		}
	}
}

func TestRestrictedReadUsesResolvedExecutable(t *testing.T) {
	t.Parallel()
	if runtime.GOOS != "darwin" {
		t.Skip("macOS Git read sandbox")
	}
	root := fixture(t)
	git(t, root, "init")
	bin := t.TempDir()
	if err := os.Symlink("/bin/echo", filepath.Join(bin, "git")); err != nil {
		t.Fatal(err)
	}
	service := New()
	service.Tools = toolsOn(bin)
	service.RestrictReadCommands = true
	var stdout bytes.Buffer
	// The snapshot PATH carries no git: it supplies the environment only.
	result := service.run(context.Background(), root, Request{
		Arguments: []string{"rev-parse", "resolved-executable-marker"},
		Snapshot:  map[string]string{"PATH": "/usr/bin:/bin"}, TimeoutMS: 5000, StdoutLimit: 4096,
	}, nil, func(event Event) error {
		if event.Kind == "stdout" {
			stdout.Write(event.Data)
		}
		return nil
	})
	if result.ExitCode != 0 || !strings.HasSuffix(stdout.String(), "rev-parse resolved-executable-marker\n") {
		t.Fatalf("resolved executable was not used: %+v stdout=%q", result, stdout.String())
	}
}

func TestDiscoveryRunsGitOnlyInChildrenWithGitEntry(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	for index := 0; index < 50; index++ {
		if err := os.Mkdir(filepath.Join(root, fmt.Sprintf("plain-%02d", index)), 0700); err != nil {
			t.Fatal(err)
		}
	}
	git(t, root, "init", "repo")
	git(t, filepath.Join(root, "repo"), "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m", "fixture")
	git(t, filepath.Join(root, "repo"), "worktree", "add", "../linked", "-b", "linked")

	realGit, err := exec.LookPath("git")
	if err != nil {
		t.Fatal(err)
	}
	tools := t.TempDir()
	log := filepath.Join(tools, "runs.log")
	wrapper := filepath.Join(tools, "git")
	script := fmt.Sprintf("#!/bin/sh\nprintf '%%s\\n' \"$2\" >> %q\nexec %q \"$@\"\n", log, realGit)
	if err := os.WriteFile(wrapper, []byte(script), 0700); err != nil {
		t.Fatal(err)
	}
	service := newTestService()
	service.Executable = wrapper

	result := service.discover(context.Background(), root)
	if len(result.Repositories) != 2 ||
		result.Repositories[0].Root != filepath.Join(root, "linked") ||
		result.Repositories[1].Root != filepath.Join(root, "repo") {
		t.Fatalf("repositories: %+v", result)
	}
	data, err := os.ReadFile(log)
	if err != nil {
		t.Fatal(err)
	}
	// The folder itself, then only the children that have a .git entry.
	want := []string{root, filepath.Join(root, "linked"), filepath.Join(root, "repo")}
	if got := strings.Fields(string(data)); !reflect.DeepEqual(got, want) {
		t.Fatalf("git ran in %q, want %q", got, want)
	}
}

func TestDiscoveryEnclosingChildrenAndWorktree(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	git(t, root, "init", "zulu")
	git(t, root, "init", "alpha")
	git(t, root, "init", "nested/grandchild")
	git(t, filepath.Join(root, "alpha"), "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m", "fixture")
	git(t, filepath.Join(root, "alpha"), "worktree", "add", "../linked", "-b", "linked")
	service := newTestService()
	result := service.discover(context.Background(), root)
	if len(result.Repositories) != 3 {
		t.Fatalf("repositories: %+v", result)
	}
	for index, name := range []string{"alpha", "linked", "zulu"} {
		if result.Repositories[index].Root != filepath.Join(root, name) {
			t.Fatal(result)
		}
	}
	if err := os.Mkdir(filepath.Join(root, "alpha", "src"), 0700); err != nil {
		t.Fatal(err)
	}
	enclosing := service.discover(context.Background(), filepath.Join(root, "alpha", "src"))
	if len(enclosing.Repositories) != 1 || enclosing.Repositories[0].Root != filepath.Join(root, "alpha") {
		t.Fatal(enclosing)
	}
	alias := filepath.Join(fixture(t), "alias")
	if err := os.Symlink(root, alias); err != nil {
		t.Fatal(err)
	}
	aliasedChildren := service.discover(context.Background(), alias)
	if len(aliasedChildren.Repositories) != 3 {
		t.Fatal(aliasedChildren)
	}
	for index, repository := range aliasedChildren.Repositories {
		if repository.Root != result.Repositories[index].Root {
			t.Fatal(aliasedChildren)
		}
	}
	aliasedEnclosing := service.discover(context.Background(), filepath.Join(alias, "alpha", "src"))
	if len(aliasedEnclosing.Repositories) != 1 || aliasedEnclosing.Repositories[0].Root != filepath.Join(root, "alpha") {
		t.Fatal(aliasedEnclosing)
	}
	invalid := service.Execute(context.Background(), Request{Method: "git.run", Repository: "fabricated", Root: root}, nil, func(Event) error { return nil })
	if invalid.Code != "invalid_repository" || invalid.DidStart {
		t.Fatal(invalid)
	}
}

func TestBinaryInputOutputAndBounds(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	git(t, root, "init", ".")
	service := newTestService()
	data := bytes.Repeat([]byte{0, 1, 2, 255, '\n'}, 500000)
	input, err := os.CreateTemp(root, "input")
	if err != nil {
		t.Fatal(err)
	}
	defer input.Close()
	if _, err := input.Write(data); err != nil {
		t.Fatal(err)
	}
	if _, err := input.Seek(0, 0); err != nil {
		t.Fatal(err)
	}
	var object bytes.Buffer
	result := service.run(context.Background(), root, Request{Arguments: []string{"hash-object", "-w", "--stdin"}, TimeoutMS: 5000, StdoutLimit: 1024}, input, func(event Event) error {
		if event.Kind == "stdout" {
			object.Write(event.Data)
		}
		return nil
	})
	if result.ExitCode != 0 || !result.DidStart {
		t.Fatal(result)
	}
	var output bytes.Buffer
	chunks := 0
	started := false
	request := Request{Arguments: []string{"cat-file", "blob", strings.TrimSpace(object.String())}, TimeoutMS: 5000, StdoutLimit: ^uint64(0)}
	result = service.run(context.Background(), root, request, nil, func(event Event) error {
		if event.Kind == "started" {
			started = true
		}
		if event.Kind == "stdout" {
			if !started || len(event.Data) > ChunkBytes {
				t.Error("invalid chunk")
			}
			chunks++
			output.Write(event.Data)
		}
		return nil
	})
	if result.ExitCode != 0 || chunks < 2 || !bytes.Equal(data, output.Bytes()) {
		t.Fatalf("binary round trip: %+v chunks=%d bytes=%d", result, chunks, output.Len())
	}
	request.StdoutLimit = 7
	output.Reset()
	result = service.run(context.Background(), root, request, nil, func(event Event) error {
		if event.Kind == "stdout" {
			output.Write(event.Data)
		}
		return nil
	})
	if result.ExitCode != 0 || !result.StdoutTruncated || output.Len() != 7 {
		t.Fatal(result, output.Len())
	}
}

func TestCancellationTimeoutMissingGitAndWriteFailure(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	script := filepath.Join(root, "fakegit")
	if err := os.WriteFile(script, []byte("#!/bin/sh\ntrap '' TERM\nsleep 30 &\nwait\n"), 0700); err != nil {
		t.Fatal(err)
	}
	service := newTestService()
	service.Executable = script
	ctx, cancel := context.WithCancel(context.Background())
	started := time.Now()
	result := service.run(ctx, root, Request{TimeoutMS: 5000}, nil, func(event Event) error {
		if event.Kind == "started" {
			cancel()
		}
		return nil
	})
	if !result.DidStart || !result.Cancelled || result.TimedOut || time.Since(started) > 3*time.Second {
		t.Fatal(result)
	}
	result = service.run(context.Background(), root, Request{TimeoutMS: 20}, nil, func(Event) error { return nil })
	if !result.TimedOut || !result.DidStart {
		t.Fatal(result)
	}
	service.Executable = filepath.Join(root, "missing")
	result = service.run(context.Background(), root, Request{TimeoutMS: 1000}, nil, func(Event) error { return nil })
	if result.DidStart || result.Code != "missing_git" {
		t.Fatal(result)
	}
	service.Executable = script
	result = service.run(context.Background(), root, Request{TimeoutMS: 5000}, nil, func(Event) error { return os.ErrClosed })
	if !result.Cancelled || !result.DidStart {
		t.Fatal(result)
	}
}

func TestRepositoryFilesAndLinkedAdministrativeMarker(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	git(t, root, "init", "main")
	main := filepath.Join(root, "main")
	git(t, main, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m", "fixture")
	git(t, main, "worktree", "add", "../linked", "-b", "linked")
	service := newTestService()
	result := service.discover(context.Background(), root)
	binding := result.Repositories[0]
	if filepath.Base(binding.Root) != "linked" {
		t.Fatal(result)
	}
	if err := os.WriteFile(filepath.Join(binding.Root, "git:MERGE_HEAD"), []byte{0, 255, 5}, 0600); err != nil {
		t.Fatal(err)
	}
	request := Request{Method: "git.read", Repository: binding.Token, Root: binding.Root, Path: "git:MERGE_HEAD", MaxBytes: ChunkBytes}
	read := service.Execute(context.Background(), request, nil, func(Event) error { return nil })
	if !bytes.Equal(read.Data, []byte{0, 255, 5}) || read.Kind != "file" {
		t.Fatal(read)
	}
	if err := os.Symlink("git:MERGE_HEAD", filepath.Join(binding.Root, "link")); err != nil {
		t.Fatal(err)
	}
	request.Path = "link"
	read = service.Execute(context.Background(), request, nil, func(Event) error { return nil })
	if read.Kind != "symlink" || string(read.Data) != "git:MERGE_HEAD" {
		t.Fatal(read)
	}
	request.Method = "git.markerStat"
	request.Marker = "MERGE_HEAD"
	read = service.Execute(context.Background(), request, nil, func(Event) error { return nil })
	if read.Kind != "missing" {
		t.Fatal(read)
	}
	request.Method = "git.markersStat"
	request.Marker = ""
	request.Markers = []string{"MERGE_HEAD", "rebase-merge", "REVERT_HEAD"}
	read = service.Execute(context.Background(), request, nil, func(Event) error { return nil })
	if read.Code != "" || len(read.Markers) != 3 || read.Markers[0].Marker != "MERGE_HEAD" || read.Markers[0].Kind != "missing" ||
		read.Markers[1].Kind != "missing" || read.Markers[2].Marker != "REVERT_HEAD" || read.Markers[2].Kind != "missing" {
		t.Fatal(read)
	}
	request.Markers = []string{"MERGE_HEAD", "../config"}
	if read = service.Execute(context.Background(), request, nil, func(Event) error { return nil }); read.Code != "invalid_path" {
		t.Fatal(read)
	}
	request.Method = "git.read"
	request.Path = "../main/config"
	read = service.Execute(context.Background(), request, nil, func(Event) error { return nil })
	if read.ExitCode == 0 {
		t.Fatal(read)
	}
}

func TestRequestedOutputLimitAbove64MiB(t *testing.T) {
	t.Parallel()
	count := uint64(0)
	sink := boundedOutput{limit: 70 * 1024 * 1024, kind: "stdout", emit: func(event Event) error { count += uint64(len(event.Data)); return nil }}
	chunk := make([]byte, ChunkBytes)
	for index := 0; index < 2300; index++ {
		if _, err := sink.Write(chunk); err != nil {
			t.Fatal(err)
		}
	}
	if count != 70*1024*1024 || !sink.truncated {
		t.Fatalf("count=%d truncated=%t", count, sink.truncated)
	}
}

func TestStartedPrecedesFastCommandOutput(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	git(t, root, "init", ".")
	service := newTestService()
	for index := 0; index < 100; index++ {
		started := false
		result := service.run(context.Background(), root, Request{Arguments: []string{"rev-parse", "--show-toplevel"}, TimeoutMS: 5000, StdoutLimit: 16384}, nil, func(event Event) error {
			if event.Kind == "started" {
				started = true
			} else if !started {
				t.Error("output preceded process start")
			}
			return nil
		})
		if !started || result.ExitCode != 0 {
			t.Fatal(result)
		}
	}
}

func TestDiscoveryReusesBindingsAcrossRefreshes(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	git(t, root, "init", ".")
	service := newTestService()
	first := service.discover(context.Background(), root)
	for index := 0; index < MaximumBindings-1; index++ {
		service.repositories[string(rune(index+1))] = "/unused"
	}
	second := service.discover(context.Background(), root)
	if len(second.Repositories) != 1 || second.Repositories[0] != first.Repositories[0] || len(service.repositories) != MaximumBindings {
		t.Fatal(second, len(service.repositories))
	}
	newRoot := t.TempDir()
	git(t, newRoot, "init", ".")
	rejected := service.discover(context.Background(), newRoot)
	if rejected.Code != "too_large" || len(service.repositories) != MaximumBindings {
		t.Fatalf("discovery at capacity: %+v", rejected)
	}
	if !service.ValidateBinding(first.Repositories[0].Token, first.Repositories[0].Root) {
		t.Fatal("discovery at capacity invalidated an existing binding")
	}
}

func TestReadMissingFileAndDisappearanceAfterStat(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	git(t, root, "init", ".")
	service := newTestService()
	binding := service.discover(context.Background(), root).Repositories[0]
	request := Request{Method: "git.read", Repository: binding.Token, Root: binding.Root, Path: "untracked", MaxBytes: ChunkBytes}
	execute := func() Result {
		return service.Execute(context.Background(), request, nil, func(Event) error { return nil })
	}
	missing := execute()
	if missing.Kind != "missing" || missing.Code != "missing" || missing.ExitCode == 0 {
		t.Fatal(missing)
	}
	path := filepath.Join(root, request.Path)
	if err := os.WriteFile(path, []byte("content"), 0600); err != nil {
		t.Fatal(err)
	}
	request.Method = "git.stat"
	if result := execute(); result.Kind != "file" || result.Size != 7 {
		t.Fatal(result)
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	request.Method = "git.read"
	if result := execute(); result.Kind != "missing" || result.ExitCode == 0 {
		t.Fatal(result)
	}
	request.Method = "git.stat"
	if result := execute(); result.Kind != "missing" || result.ExitCode != 0 {
		t.Fatal(result)
	}
	if err := os.WriteFile(path, []byte("new"), 0600); err != nil {
		t.Fatal(err)
	}
	request.Method = "git.read"
	if result := execute(); result.ExitCode != 0 || string(result.Data) != "new" {
		t.Fatal(result)
	}
}

func TestGitHubCheckoutCommandForms(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	git(t, root, "init", "-b", "main")
	git(t, root, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m", "fixture")
	head, err := exec.Command("git", "-C", root, "rev-parse", "HEAD").Output()
	if err != nil {
		t.Fatal(err)
	}
	oid := strings.TrimSpace(string(head))
	git(t, root, "remote", "add", "origin", "https://github.com/owner/repository.git")
	git(t, root, "update-ref", "refs/remotes/origin/topic", oid)
	service := newTestService()
	binding := service.discover(context.Background(), root).Repositories[0]
	for _, args := range [][]string{{"checkout", "main", "--"}, {"checkout", "-b", "pr", oid, "--"}, {"checkout", "--track", "-b", "topic", "refs/remotes/origin/topic", "--"}} {
		result := service.Execute(context.Background(), Request{Method: "git.run", Repository: binding.Token, Root: root, Arguments: args, TimeoutMS: 5000, StdoutLimit: 1024, StderrLimit: 1024}, nil, func(Event) error { return nil })
		if !result.DidStart || result.ExitCode != 0 {
			t.Fatal(args, result)
		}
	}
	for _, args := range [][]string{{"checkout", "-f", "main", "--"}, {"checkout", "--", "file"}, {"checkout", "-b", "pr", "--force", "--"}, {"checkout", "-B", "main", oid, "--"}} {
		if validArguments(args) {
			t.Fatal("unsafe checkout accepted", args)
		}
	}
}

func TestMergeBaseIsAllowed(t *testing.T) {
	t.Parallel()
	if !validArguments([]string{"merge-base", "refs/heads/main", "HEAD"}) {
		t.Fatal("merge-base rejected")
	}
}

func TestNetworkVariantArgumentsAreAccepted(t *testing.T) {
	t.Parallel()
	for _, args := range [][]string{
		{"fetch", "--prune", "--", "origin"},
		{"fetch", "--all"},
		{"pull", "--no-edit", "--no-rebase", "origin", "refs/heads/main"},
		{"pull", "--rebase", "origin", "refs/heads/main"},
		{"push", "--porcelain", "--delete", "--force-with-lease=refs/heads/feature:" + strings.Repeat("a", 40), "--", "origin", "refs/heads/feature"},
		{"ls-remote", "--symref", "--", "origin", "HEAD"},
	} {
		if !validArguments(args) {
			t.Fatalf("network variant rejected: %v", args)
		}
	}
}

func TestRejectDiffOutputFileArguments(t *testing.T) {
	t.Parallel()
	for _, args := range [][]string{{"diff", "--output", "victim"}, {"diff", "--output=victim"}, {"diff", "--outp=victim"}, {"fetch", "--upload-pa=touch pwned", "origin"}, {"push", "--rec", "cmd", "origin"}, {"pull", "--ex=cmd"}} {
		if validArguments(args) {
			t.Fatalf("write option allowed: %v", args)
		}
	}
	for _, args := range [][]string{{"add", "--", "--upload-pa"}, {"fetch", "--prune", "origin"}, {"diff", "--"}} {
		if !validArguments(args) {
			t.Fatalf("safe arguments rejected: %v", args)
		}
	}
}
