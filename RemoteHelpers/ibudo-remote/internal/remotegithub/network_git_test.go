package remotegithub

import (
	"context"
	"encoding/base64"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-remote/internal/remotegit"
)

// A token that only a shell prompt hook sets must reach git's credential helper
// when a network command runs through the service wiring.
func TestNetworkGitReceivesTokenFromPromptHook(t *testing.T) {
	t.Parallel()
	shell, err := exec.LookPath("bash")
	if err != nil {
		t.Skip("bash unavailable")
	}
	output, err := exec.Command("xcrun", "--find", "git").Output()
	if err != nil {
		t.Skip("xcrun cannot find git")
	}
	realGit := strings.TrimSpace(string(output))

	const token = "prompt-hook-token"
	var authorized, challenged atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") == "Basic "+base64.StdEncoding.EncodeToString([]byte("user:"+token)) {
			authorized.Add(1)
			http.NotFound(w, r)
			return
		}
		challenged.Add(1)
		w.Header().Set("WWW-Authenticate", `Basic realm="fixture"`)
		w.WriteHeader(http.StatusUnauthorized)
	}))
	defer server.Close()

	home := t.TempDir()
	root, _ := filepath.EvalSymlinks(t.TempDir())
	// Bash on macOS may replace HOME, so a wrapper selects a private rc file.
	rc := filepath.Join(home, "rc")
	if err = os.WriteFile(rc, []byte("export PROMPT_COMMAND='export FAKE_TOKEN="+token+"'\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	wrapper := filepath.Join(home, "bash")
	if err = os.WriteFile(wrapper, []byte("#!/bin/sh\nshift; shift; exec '"+shell+"' --noprofile --rcfile '"+rc+"' -i \"$@\""), 0o700); err != nil {
		t.Fatal(err)
	}
	helper := filepath.Join(home, "credential-helper")
	if err = os.WriteFile(helper, []byte("#!/bin/sh\ncat >/dev/null\necho username=user\necho password=$FAKE_TOKEN\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{{"init", "--quiet"}, {"config", "--add", "credential.helper", ""}, {"config", "--add", "credential.helper", helper}} {
		if out, err := exec.Command(realGit, append([]string{"-C", root}, args...)...).CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v: %s", args, err, out)
		}
	}

	git := remotegit.New()
	git.Tools = processTools()
	git.Executable = realGit
	discovered := git.Execute(context.Background(), remotegit.Request{Method: "git.discover", CWD: root}, nil, func(remotegit.Event) error { return nil })
	if len(discovered.Repositories) != 1 {
		t.Fatal(discovered)
	}
	service := New(git)
	t.Cleanup(service.Close)
	baseline := map[string]string{"HOME": home, "PATH": filepath.Dir(realGit) + ":/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"}
	service.resolve = func(ctx context.Context, root string, _ map[string]string) (map[string]string, error) {
		return captureEnvironment(ctx, root, wrapper, home, baseline)
	}
	git.NetworkEnvironment = service.NetworkEnvironment

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	binding := discovered.Repositories[0]
	// The 404 after authentication fails the fetch; only the credential exchange matters.
	git.Execute(ctx, remotegit.Request{Method: "git.run", Repository: binding.Token, Root: binding.Root, Arguments: []string{"fetch", server.URL + "/repo.git"}, TimeoutMS: 20000, StdoutLimit: 4096, StderrLimit: 4096}, nil, func(remotegit.Event) error { return nil })
	if challenged.Load() == 0 || authorized.Load() == 0 {
		t.Fatalf("credential helper did not receive the hook token: challenged=%d authorized=%d", challenged.Load(), authorized.Load())
	}
}
