package remotegithub

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"ibudo-remote/internal/remotegit"
)

func TestFetchValidatesEffectiveURLAndScopesCredentials(t *testing.T) {
	t.Parallel()
	service, request := fixture(t)
	configure := func(args ...string) {
		t.Helper()
		if err := exec.Command("git", append([]string{"-C", request.Root}, args...)...).Run(); err != nil {
			t.Fatal(err)
		}
	}
	configure("remote", "add", "origin", "https://github.com/owner/repository.git")
	service.resolve = func(context.Context, string, map[string]string) (map[string]string, error) {
		return map[string]string{"PATH": "/usr/bin:/bin", "GH_TOKEN": "synthetic", "GIT_TRACE": "1", "GIT_CURL_VERBOSE": "1"}, nil
	}
	request.Context = execute(service, request).Context
	w, ok := service.get(request)
	if !ok {
		t.Fatal("no context")
	}
	request.Method = "git.run"
	request.GitHubContext = request.Context
	request.Arguments = []string{"fetch", "--", "origin", "refs/heads/main"}
	request.GitHubFetchRepositories = []remotegit.GitHubRepository{{Host: "github.com", NameWithOwner: "owner/repository"}}
	env, code := service.fetchEnvironment(context.Background(), w, request)
	if code != "" || env["GIT_CONFIG_COUNT"] != "4" || env["GIT_TRACE"] != "" || env["GIT_CURL_VERBOSE"] != "" || env["GIT_CONFIG_KEY_2"] != "http.https://github.com/owner/repository.git.followRedirects" || env["GIT_CONFIG_VALUE_2"] != "false" {
		t.Fatal("scoped authentication settings absent", code)
	}
	if !strings.HasPrefix(env["GIT_CONFIG_VALUE_1"], "Authorization: Basic ") {
		t.Fatal("missing private authorization")
	}
	if w.environment["GIT_TRACE"] != "1" || w.environment["GIT_CONFIG_COUNT"] != "" {
		t.Fatal("mutated immutable workflow snapshot")
	}
	configure("config", "url.https://evil.example/.insteadOf", "https://github.com/")
	if _, code = service.fetchEnvironment(context.Background(), w, request); code != "invalidRequest" {
		t.Fatal("rewritten destination not refused")
	}
}
func TestContextGitSharesSnapshotAndRejectsDifferentBinding(t *testing.T) {
	t.Parallel()
	service, request := fixture(t)
	request.GitHubContext = execute(service, request).Context
	request.Method = "git.run"
	request.Arguments = []string{"rev-parse", "--show-toplevel"}
	request.StdoutLimit = 16384
	var output strings.Builder
	result := service.Git(context.Background(), request, nil, func(event remotegit.Event) error {
		if event.Kind == "stdout" {
			output.Write(event.Data)
		}
		return nil
	})
	if result.ExitCode != 0 || strings.TrimSpace(output.String()) != request.Root {
		t.Fatal(result)
	}
	request.Repository = "different"
	result = service.Git(context.Background(), request, nil, func(remotegit.Event) error { return nil })
	if result.DidStart || result.Code != "invalid_repository" {
		t.Fatal(result)
	}
}

func TestCleanupFetchShapeUsesVerifiedRepositoryAllowlist(t *testing.T) {
	t.Parallel()
	service, request := fixture(t)
	// The cleanup coordinator refreshes the verified remote branch before deleting
	// a local branch. Exercise its exact command shape through the helper adapter.
	gitPath, err := exec.LookPath("git")
	if err != nil {
		t.Fatal(err)
	}
	if err = exec.Command(gitPath, "-C", request.Root, "remote", "add", "origin", "https://github.com/owner/repository.git").Run(); err != nil {
		t.Fatal(err)
	}
	tools := t.TempDir()
	marker := filepath.Join(tools, "fetched")
	script := "#!/bin/sh\ncase \"$*\" in\n*'ls-remote --get-url -- origin') exec '" + gitPath + "' \"$@\" ;;\n*'fetch --no-tags -- origin refs/heads/main')\n [ \"$GIT_CONFIG_COUNT\" = 4 ] || exit 41\n [ \"$GIT_CONFIG_KEY_2\" = http.https://github.com/owner/repository.git.followRedirects ] || exit 42\n [ \"$GIT_CONFIG_VALUE_2\" = false ] || exit 43\n [ -z \"$GIT_TRACE$GIT_CURL_VERBOSE\" ] || exit 44\n : > '" + marker + "' ;;\n*) exit 45 ;;\nesac\n"
	if err = os.WriteFile(filepath.Join(tools, "git"), []byte(script), 0700); err != nil {
		t.Fatal(err)
	}
	service.git.Tools = processTools(tools)
	service.resolve = func(context.Context, string, map[string]string) (map[string]string, error) {
		return map[string]string{"PATH": tools + ":/usr/bin:/bin", "GH_TOKEN": "synthetic", "GIT_TRACE": "1", "GIT_CURL_VERBOSE": "1"}, nil
	}
	request.GitHubContext = execute(service, request).Context
	request.Method = "git.run"
	request.Arguments = []string{"fetch", "--no-tags", "--", "origin", "refs/heads/main"}
	request.GitHubFetchRepositories = []remotegit.GitHubRepository{{Host: "github.com", NameWithOwner: "owner/repository"}}
	result := service.Git(context.Background(), request, nil, func(remotegit.Event) error { return nil })
	if !result.DidStart || result.ExitCode != 0 {
		t.Fatal(result)
	}
	if _, err = os.Stat(marker); err != nil {
		t.Fatal("cleanup fetch not dispatched")
	}
	if err = os.Remove(marker); err != nil {
		t.Fatal(err)
	}
	request.GitHubFetchRepositories = nil
	result = service.Git(context.Background(), request, nil, func(remotegit.Event) error { return nil })
	if result.DidStart || result.Code != "github_invalidRequest" {
		t.Fatal("unverified cleanup fetch dispatched", result)
	}
	if _, err = os.Stat(marker); !os.IsNotExist(err) {
		t.Fatal("unverified cleanup fetch executed")
	}
}
