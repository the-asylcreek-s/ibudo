package remotegit

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
)

// fakeGit is a git stand-in that records its environment.
type fakeGit struct{ bin, dump string }

func newFakeGit(t *testing.T) fakeGit {
	t.Helper()
	directory := fixture(t)
	fake := fakeGit{bin: directory, dump: filepath.Join(directory, "environment")}
	script := "#!/bin/sh\n/usr/bin/env > '" + fake.dump + "'\n"
	if err := os.WriteFile(filepath.Join(directory, "git"), []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	return fake
}

func (fake fakeGit) path() string { return filepath.Join(fake.bin, "git") }

// environment returns what the last git run saw, or nil if git never ran.
func (fake fakeGit) environment(t *testing.T) map[string]string {
	t.Helper()
	data, err := os.ReadFile(fake.dump)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		t.Fatal(err)
	}
	values := map[string]string{}
	for _, line := range strings.Split(strings.TrimSpace(string(data)), "\n") {
		if key, value, ok := strings.Cut(line, "="); ok {
			values[key] = value
		}
	}
	return values
}

type networkFixture struct {
	service *Service
	request Request
	fake    fakeGit
	calls   *atomic.Int32
}

// newNetworkFixture binds a service to a temp root. The hook counts its calls and returns owner.
func newNetworkFixture(t *testing.T, arguments []string, owner map[string]string, hookError error) networkFixture {
	t.Helper()
	fake := newFakeGit(t)
	root := fixture(t)
	service := newTestService()
	service.repositories["repository"] = root
	calls := &atomic.Int32{}
	service.NetworkEnvironment = func(context.Context, string) (map[string]string, error) {
		calls.Add(1)
		return owner, hookError
	}
	return networkFixture{
		service: service,
		fake:    fake,
		calls:   calls,
		request: Request{Method: "git.run", Repository: "repository", Root: root, Arguments: arguments, TimeoutMS: 10000, StdoutLimit: 1024, StderrLimit: 1024},
	}
}

func (f networkFixture) run(t *testing.T) Result {
	t.Helper()
	result := f.service.Execute(context.Background(), f.request, nil, func(Event) error { return nil })
	if result.Code != "" || result.ExitCode != 0 {
		t.Fatalf("git did not run: %+v", result)
	}
	return result
}

func TestNetworkCommandUsesOwnerEnvironment(t *testing.T) {
	t.Parallel()
	for _, arguments := range [][]string{{"fetch", "origin"}, {"pull"}, {"push", "origin", "main"}, {"--literal-pathspecs", "fetch"}, {"ls-remote", "--", "origin", "HEAD"}} {
		f := newNetworkFixture(t, arguments, nil, nil)
		// Executable stays "git": the resolver, not the owner's PATH, selects the binary.
		f.service.Tools = toolsOn(f.fake.bin)
		owner := map[string]string{"PATH": "/usr/bin:/bin", "FAKE_TOKEN": "owner-token"}
		f.service.NetworkEnvironment = func(context.Context, string) (map[string]string, error) {
			f.calls.Add(1)
			return owner, nil
		}
		f.run(t)
		environment := f.fake.environment(t)
		if f.calls.Load() != 1 || environment["FAKE_TOKEN"] != "owner-token" {
			t.Errorf("%q: calls=%d, owner environment missing", arguments, f.calls.Load())
		}
	}
}

func TestNonNetworkCommandSkipsHook(t *testing.T) {
	t.Parallel()
	f := newNetworkFixture(t, []string{"status"}, map[string]string{"FAKE_TOKEN": "owner-token"}, nil)
	f.service.Executable = f.fake.path()
	f.run(t)
	if f.calls.Load() != 0 || f.fake.environment(t)["FAKE_TOKEN"] != "" {
		t.Fatal("status used the owner environment")
	}
}

func TestLsRemoteGetURLSkipsHook(t *testing.T) {
	t.Parallel()
	f := newNetworkFixture(t, []string{"ls-remote", "--get-url", "--", "origin"}, map[string]string{"FAKE_TOKEN": "owner-token"}, nil)
	f.service.Executable = f.fake.path()
	f.run(t)
	if f.calls.Load() != 0 || f.fake.environment(t)["FAKE_TOKEN"] != "" {
		t.Fatal("ls-remote --get-url used the owner environment")
	}
}

func TestNetworkCommandClassification(t *testing.T) {
	t.Parallel()
	for arguments, want := range map[string]bool{
		"fetch origin":         true,
		"fetch --prune origin": true,
		"fetch":                true,
		"fetch . refs/remotes/origin/a:refs/heads/a": false,
		"fetch --no-write-fetch-head . a:b":          false,
		"pull":                                       true,
		"push":                                       true,
		"--literal-pathspecs fetch":                  true,
		"ls-remote origin":                           true,
		"ls-remote -- --get-url":                     true,
		"ls-remote --get-url -- origin":              false,
		"--literal-pathspecs ls-remote --get-url":    false,
		"status":                false,
		"remote get-url origin": false,
		"merge origin/main":     false,
		"":                      false,
	} {
		if got := networkCommand(strings.Fields(arguments)); got != want {
			t.Errorf("%q: got %v, want %v", arguments, got, want)
		}
	}
}

func TestHookFailureFallsBack(t *testing.T) {
	t.Parallel()
	f := newNetworkFixture(t, []string{"fetch", "origin"}, nil, errors.New("unsupported_shell"))
	f.service.Executable = f.fake.path()
	f.run(t)
	if f.calls.Load() != 1 {
		t.Fatal("hook not called")
	}
	environment := f.fake.environment(t)
	if environment == nil || environment["GIT_TERMINAL_PROMPT"] != "0" || environment["FAKE_TOKEN"] != "" {
		t.Fatal("git did not run with the plain environment")
	}
}

func TestForcedKeysOverrideCapturedEnvironment(t *testing.T) {
	t.Parallel()
	owner := map[string]string{
		"GIT_TERMINAL_PROMPT": "1", "GIT_OPTIONAL_LOCKS": "1", "GIT_PAGER": "less", "PAGER": "less", "NO_COLOR": "0",
		"GIT_DIR": "/elsewhere", "GIT_WORK_TREE": "/elsewhere", "KEEP": "kept",
	}
	f := newNetworkFixture(t, []string{"push"}, owner, nil)
	f.service.Executable = f.fake.path()
	f.run(t)
	environment := f.fake.environment(t)
	for key, want := range map[string]string{"GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0", "GIT_PAGER": "cat", "PAGER": "cat", "NO_COLOR": "1", "KEEP": "kept"} {
		if environment[key] != want {
			t.Errorf("%s = %q, want %q", key, environment[key], want)
		}
	}
	if _, present := environment["GIT_DIR"]; present {
		t.Error("GIT_DIR leaked")
	}
	if _, present := environment["GIT_WORK_TREE"]; present {
		t.Error("GIT_WORK_TREE leaked")
	}
}

func TestExplicitSnapshotWins(t *testing.T) {
	t.Parallel()
	f := newNetworkFixture(t, []string{"fetch", "origin"}, map[string]string{"FAKE_TOKEN": "owner-token"}, nil)
	f.service.Executable = f.fake.path()
	f.request.Snapshot = map[string]string{"FAKE_TOKEN": "snapshot-token"}
	f.run(t)
	if f.calls.Load() != 0 || f.fake.environment(t)["FAKE_TOKEN"] != "snapshot-token" {
		t.Fatal("explicit snapshot was replaced")
	}
}

func TestHookCancellationCancelsGit(t *testing.T) {
	t.Parallel()
	f := newNetworkFixture(t, []string{"fetch", "origin"}, nil, nil)
	f.service.Executable = f.fake.path()
	ctx, cancel := context.WithCancel(context.Background())
	f.service.NetworkEnvironment = func(ctx context.Context, _ string) (map[string]string, error) {
		cancel()
		<-ctx.Done()
		return nil, ctx.Err()
	}
	result := f.service.Execute(ctx, f.request, nil, func(Event) error { return nil })
	if !result.Cancelled || result.DidStart || f.fake.environment(t) != nil {
		t.Fatalf("cancellation did not stop git: %+v", result)
	}
}
