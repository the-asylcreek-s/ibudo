package remotegit

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-remote/toolpath"
)

// TestMain lets the test binary stand in for a git that exits with a chosen code.
func TestMain(m *testing.M) {
	if code := os.Getenv("IBUDO_TEST_GIT_EXIT"); code != "" {
		if file := os.Getenv("IBUDO_TEST_GIT_ARGV0"); file != "" {
			_ = os.WriteFile(file, []byte(os.Args[0]), 0o600)
		}
		if counter := os.Getenv("IBUDO_TEST_GIT_COUNTER"); counter != "" {
			if file, err := os.OpenFile(counter, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600); err == nil {
				file.WriteString("run\n")
				file.Close()
			}
		}
		status, _ := strconv.Atoi(code)
		os.Exit(status)
	}
	os.Exit(m.Run())
}

func writeExecutable(t *testing.T, path, contents string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(contents), 0o700); err != nil {
		t.Fatal(err)
	}
}

func toolsIn(directories ...string) *toolpath.Resolver {
	list := strings.Join(directories, string(os.PathListSeparator))
	return &toolpath.Resolver{Path: func(context.Context) (string, error) { return list, nil }}
}

func discard(Event) error { return nil }

func TestRelativeSnapshotPathNeverStartsRepositoryGit(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	marker := filepath.Join(root, "ran")
	writeExecutable(t, filepath.Join(root, "git"), "#!/bin/sh\n: > '"+marker+"'\n")
	for _, restricted := range []bool{false, true} {
		service := New()
		service.Tools = toolsIn(t.TempDir())
		service.RestrictReadCommands = restricted
		for _, path := range []string{".:", "", ":", "./"} {
			result := service.run(context.Background(), root, Request{
				Arguments: []string{"rev-parse", "HEAD"}, Snapshot: map[string]string{"PATH": path}, TimeoutMS: 5000, StdoutLimit: 1024,
			}, nil, discard)
			if result.Code != "missing_git" || result.DidStart || result.ExitCode != 127 {
				t.Fatalf("PATH %q restricted=%v: %+v", path, restricted, result)
			}
		}
	}
	if _, err := os.Stat(marker); err == nil {
		t.Fatal("repository git was started")
	}
}

func TestSandboxable(t *testing.T) {
	t.Parallel()
	if runtime.GOOS != "darwin" {
		t.Skip("Mach-O check")
	}
	directory := t.TempDir()
	script := filepath.Join(directory, "script")
	writeExecutable(t, script, "#!/bin/sh\n")
	link := filepath.Join(directory, "link")
	if err := os.Symlink(script, link); err != nil {
		t.Fatal(err)
	}
	empty := filepath.Join(directory, "empty")
	writeExecutable(t, empty, "")
	executable, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	machLink := filepath.Join(directory, "mach-link")
	if err := os.Symlink("/bin/echo", machLink); err != nil {
		t.Fatal(err)
	}
	for name, test := range map[string]struct {
		path string
		want bool
	}{
		"script":           {script, false},
		"symlink to shell": {link, false},
		"empty file":       {empty, false},
		"directory":        {directory, false},
		"missing":          {filepath.Join(directory, "missing"), false},
		"thin Mach-O":      {executable, true},
		"fat Mach-O":       {"/bin/echo", true},
		"link to fat":      {machLink, true},
	} {
		if got := sandboxable(test.path); got != test.want {
			t.Errorf("%s: %v, want %v", name, got, test.want)
		}
	}
}

func TestToolchainGitFollowsDeveloperLink(t *testing.T) {
	t.Parallel()
	directory := t.TempDir()
	first, second := filepath.Join(directory, "first"), filepath.Join(directory, "second")
	writeExecutable(t, filepath.Join(first, "usr/bin/git"), "#!/bin/sh\n")
	writeExecutable(t, filepath.Join(second, "usr/bin/git"), "#!/bin/sh\n")
	link := filepath.Join(directory, "link")
	service := New()
	service.devLink = link
	service.developerDirs = []string{}
	if got, ok := service.toolchainGit(nil); ok {
		t.Fatalf("no link yet: %q", got)
	}
	if err := os.Symlink(first, link); err != nil {
		t.Fatal(err)
	}
	if got, _ := service.toolchainGit(nil); got != filepath.Join(first, "usr/bin/git") {
		t.Fatal(got)
	}
	if err := os.Remove(link); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(second, link); err != nil {
		t.Fatal(err)
	}
	if got, _ := service.toolchainGit(nil); got != filepath.Join(second, "usr/bin/git") {
		t.Fatalf("retargeted link not followed: %q", got)
	}
	env := []string{"DEVELOPER_DIR=" + first}
	if got, _ := service.toolchainGit(env); got != filepath.Join(first, "usr/bin/git") {
		t.Fatalf("DEVELOPER_DIR must win: %q", got)
	}
	service.developerDirs = []string{first}
	if err := os.Remove(link); err != nil {
		t.Fatal(err)
	}
	if got, _ := service.toolchainGit(nil); got != filepath.Join(first, "usr/bin/git") {
		t.Fatalf("fallback directory: %q", got)
	}
}

func TestRestrictedReadRunsToolchainWhenResolvedGitIsScript(t *testing.T) {
	t.Parallel()
	if runtime.GOOS != "darwin" {
		t.Skip("macOS Git read sandbox")
	}
	root := fixture(t)
	git(t, root, "init")
	scriptMarker := filepath.Join(root, "script-ran")
	scripts := t.TempDir()
	writeExecutable(t, filepath.Join(scripts, "git"), "#!/bin/sh\n: > '"+scriptMarker+"'\n")
	toolchain := t.TempDir()
	if err := os.MkdirAll(filepath.Join(toolchain, "usr/bin"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("/bin/echo", filepath.Join(toolchain, "usr/bin/git")); err != nil {
		t.Fatal(err)
	}
	service := New()
	service.Tools = toolsIn(scripts)
	service.RestrictReadCommands = true
	var stdout bytes.Buffer
	result := service.run(context.Background(), root, Request{
		Arguments: []string{"rev-parse", "toolchain-marker"}, Environment: map[string]string{"DEVELOPER_DIR": toolchain},
		TimeoutMS: 5000, StdoutLimit: 4096,
	}, nil, func(event Event) error {
		if event.Kind == "stdout" {
			stdout.Write(event.Data)
		}
		return nil
	})
	if result.ExitCode != 0 || !strings.HasSuffix(stdout.String(), "rev-parse toolchain-marker\n") {
		t.Fatalf("toolchain git did not run: %+v stdout=%q", result, stdout.String())
	}
	if _, err := os.Stat(scriptMarker); err == nil {
		t.Fatal("script git ran")
	}
}

func TestRestrictedReadExecutesTheSymlinkPathNotItsTarget(t *testing.T) {
	t.Parallel()
	if runtime.GOOS != "darwin" {
		t.Skip("macOS Git read sandbox")
	}
	root := fixture(t)
	link, _, environment := fakeExit(t, 0)
	argv0 := filepath.Join(filepath.Dir(link), "argv0")
	environment["IBUDO_TEST_GIT_ARGV0"] = argv0
	service := New()
	service.Tools = toolsIn(filepath.Dir(link))
	service.RestrictReadCommands = true
	result := service.run(context.Background(), root, Request{
		Arguments: []string{"rev-parse", "HEAD"}, Environment: environment, TimeoutMS: 5000, StdoutLimit: 1024,
	}, nil, discard)
	if !result.DidStart || result.ExitCode != 0 {
		t.Fatalf("result: %+v", result)
	}
	got, err := os.ReadFile(argv0)
	if err != nil || string(got) != link {
		t.Fatalf("argv[0] = %q (%v), want the symlink %q", got, err, link)
	}
}

func TestSymlinkToLauncherNeverRunsTheLauncher(t *testing.T) {
	t.Parallel()
	if runtime.GOOS != "darwin" {
		t.Skip("macOS launcher")
	}
	root := fixture(t)
	directory := t.TempDir()
	if err := os.Symlink(launcherGit, filepath.Join(directory, "git")); err != nil {
		t.Fatal(err)
	}
	toolchain := t.TempDir()
	if err := os.MkdirAll(filepath.Join(toolchain, "usr/bin"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("/bin/echo", filepath.Join(toolchain, "usr/bin/git")); err != nil {
		t.Fatal(err)
	}
	for _, restricted := range []bool{true, false} {
		service := New()
		service.Tools = toolsIn(directory)
		service.RestrictReadCommands = restricted
		service.devLink = filepath.Join(t.TempDir(), "missing-link")
		service.developerDirs = []string{}
		run := func(developerDir string) (Result, string) {
			var stdout bytes.Buffer
			result := service.run(context.Background(), root, Request{
				Arguments: []string{"rev-parse", "HEAD"}, Environment: map[string]string{"DEVELOPER_DIR": developerDir},
				TimeoutMS: 5000, StdoutLimit: 1024,
			}, nil, func(event Event) error {
				if event.Kind == "stdout" {
					stdout.Write(event.Data)
				}
				return nil
			})
			return result, stdout.String()
		}
		if result, _ := run("/var/empty"); result.Code != "missing_git" || result.DidStart {
			t.Fatalf("restricted=%v without toolchain: %+v", restricted, result)
		}
		if result, stdout := run(toolchain); result.ExitCode != 0 || !strings.HasSuffix(stdout, "rev-parse HEAD\n") {
			t.Fatalf("restricted=%v with toolchain: %+v stdout=%q", restricted, result, stdout)
		}
	}
}

func TestMissingToolchainBehindLauncherIsMissingGit(t *testing.T) {
	t.Parallel()
	if runtime.GOOS != "darwin" {
		t.Skip("macOS launcher")
	}
	root := fixture(t)
	for _, restricted := range []bool{true, false} {
		service := New()
		service.Tools = toolsIn("/usr/bin")
		service.RestrictReadCommands = restricted
		service.devLink = filepath.Join(t.TempDir(), "missing-link")
		service.developerDirs = []string{}
		// A read, and a mutation that must not reach the launcher either.
		for _, arguments := range [][]string{{"rev-parse", "HEAD"}, {"commit", "-m", "x"}} {
			result := service.run(context.Background(), root, Request{
				Arguments: arguments, Environment: map[string]string{"DEVELOPER_DIR": "/var/empty"}, TimeoutMS: 5000, StdoutLimit: 1024,
			}, nil, discard)
			if result.Code != "missing_git" || result.DidStart || result.ExitCode != 127 {
				t.Fatalf("%q restricted=%v: %+v", arguments, restricted, result)
			}
		}
	}
}

// fakeExit runs the test binary as git; it records each start in the returned counter file.
func fakeExit(t *testing.T, status int) (path string, counter string, environment map[string]string) {
	t.Helper()
	executable, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	directory := t.TempDir()
	path = filepath.Join(directory, "git")
	if err := os.Symlink(executable, path); err != nil {
		t.Fatal(err)
	}
	counter = filepath.Join(directory, "count")
	return path, counter, map[string]string{"IBUDO_TEST_GIT_EXIT": strconv.Itoa(status), "IBUDO_TEST_GIT_COUNTER": counter}
}

func starts(t *testing.T, counter string) int {
	t.Helper()
	data, err := os.ReadFile(counter)
	if os.IsNotExist(err) {
		return 0
	}
	if err != nil {
		t.Fatal(err)
	}
	return strings.Count(string(data), "run\n")
}

func TestExit127AfterStartIsNotReplayedAndForgetsGit(t *testing.T) {
	t.Parallel()
	cases := map[string]struct {
		arguments  []string
		restricted bool
	}{
		"mutation":        {[]string{"commit", "-m", "x"}, false},
		"restricted read": {[]string{"rev-parse", "HEAD"}, true},
	}
	for name, test := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			if test.restricted && runtime.GOOS != "darwin" {
				t.Skip("macOS Git read sandbox")
			}
			root := fixture(t)
			stale, counter, environment := fakeExit(t, 127)
			earlier := t.TempDir()
			service := New()
			service.RestrictReadCommands = test.restricted
			service.Tools = toolsIn(earlier, filepath.Dir(stale))
			result := service.run(context.Background(), root, Request{Arguments: test.arguments, Environment: environment, TimeoutMS: 5000, StdoutLimit: 1024}, nil, discard)
			if !result.DidStart || result.ExitCode != 127 || result.Code != "" {
				t.Fatalf("result: %+v", result)
			}
			if got := starts(t, counter); got != 1 {
				t.Fatalf("git started %d times", got)
			}
			// A git installed earlier on the PATH wins only if the stale entry was dropped.
			installed := filepath.Join(earlier, "git")
			if err := os.Symlink(stale, installed); err != nil {
				t.Fatal(err)
			}
			if got, err := service.Tools.Resolve(context.Background(), "git"); err != nil || got != installed {
				t.Fatalf("resolved %q %v, want %q", got, err, installed)
			}
		})
	}
}

func TestStartNotFoundIsMissingGitAndForgetsGit(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	earlier, broken := t.TempDir(), t.TempDir()
	// A script whose interpreter is gone fails to start with not-found.
	writeExecutable(t, filepath.Join(broken, "git"), "#!/nonexistent/interpreter\n")
	service := New()
	service.Tools = toolsIn(earlier, broken)
	result := service.run(context.Background(), root, Request{Arguments: []string{"commit"}, TimeoutMS: 5000, StdoutLimit: 1024}, nil, discard)
	if result.DidStart || result.ExitCode != 127 || result.Code != "missing_git" {
		t.Fatalf("result: %+v", result)
	}
	installed := filepath.Join(earlier, "git")
	writeExecutable(t, installed, "#!/bin/sh\n")
	if got, err := service.Tools.Resolve(context.Background(), "git"); err != nil || got != installed {
		t.Fatalf("resolved %q %v, want %q", got, err, installed)
	}
}

func TestGitInstalledAheadOfLauncherIsPickedUpWithoutRestart(t *testing.T) {
	t.Parallel()
	if runtime.GOOS != "darwin" {
		t.Skip("the /usr/bin/git launcher exists only on macOS")
	}
	directory := t.TempDir()
	service := New()
	service.Tools = &toolpath.Resolver{Path: func(context.Context) (string, error) { return directory + ":/usr/bin", nil }}
	service.devLink = filepath.Join(t.TempDir(), "missing-link")
	service.developerDirs = []string{}
	if path, found := service.gitBinary(t.Context(), nil); found {
		t.Fatalf("gitBinary = %q without a toolchain", path)
	}
	git := filepath.Join(directory, "git")
	if err := os.WriteFile(git, []byte("#!/bin/sh\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if path, found := service.gitBinary(t.Context(), nil); !found || path != git {
		t.Fatalf("gitBinary = %q %v after install, want %q", path, found, git)
	}
}

func TestGitInNewPathDirectoryIsPickedUpWithoutRestart(t *testing.T) {
	t.Parallel()
	if runtime.GOOS != "darwin" {
		t.Skip("the /usr/bin/git launcher exists only on macOS")
	}
	added := t.TempDir()
	var captures atomic.Int32
	var clock atomic.Int64
	service := New()
	service.Tools = &toolpath.Resolver{
		Path: func(context.Context) (string, error) {
			if captures.Add(1) == 1 {
				return "/usr/bin", nil
			}
			return added + ":/usr/bin", nil
		},
		Now: func() time.Time { return time.Unix(clock.Load(), 0) },
	}
	service.devLink = filepath.Join(t.TempDir(), "missing-link")
	service.developerDirs = []string{}
	if path, found := service.gitBinary(t.Context(), nil); found {
		t.Fatalf("gitBinary = %q without a toolchain", path)
	}
	git := filepath.Join(added, "git")
	if err := os.WriteFile(git, []byte("#!/bin/sh\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	clock.Add(31)
	service.gitBinary(t.Context(), nil) // recaptures PATH: the shell profile now adds the directory
	if path, found := service.gitBinary(t.Context(), nil); !found || path != git {
		t.Fatalf("gitBinary = %q %v after install, want %q", path, found, git)
	}
}
