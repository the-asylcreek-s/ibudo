package remotegithub

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"ibudo-remote/internal/remotegit"
)

func fixture(t *testing.T) (*Service, remotegit.Request) {
	t.Helper()
	root := t.TempDir()
	root, _ = filepath.EvalSymlinks(root)
	if err := exec.Command("git", "-C", root, "init", "--quiet").Run(); err != nil {
		t.Fatal(err)
	}
	git := remotegit.New()
	git.Tools = processTools()
	result := git.Execute(context.Background(), remotegit.Request{Method: "git.discover", CWD: root}, nil, func(remotegit.Event) error { return nil })
	if len(result.Repositories) != 1 {
		t.Fatal(result)
	}
	service := New(git)
	t.Cleanup(service.Close)
	service.resolve = func(context.Context, string, map[string]string) (map[string]string, error) {
		return map[string]string{"PATH": "/usr/bin:/bin", "GH_TOKEN": "synthetic"}, nil
	}
	binding := result.Repositories[0]
	request := remotegit.Request{Method: "github.begin", Repository: binding.Token, Root: binding.Root, TimeoutMS: 5000}
	return service, request
}
func execute(service *Service, request remotegit.Request) remotegit.Result {
	return service.Execute(context.Background(), request, nil, func(remotegit.Event) error { return nil })
}
func TestContextBindingFreshnessEndAndCapacity(t *testing.T) {
	t.Parallel()
	service, request := fixture(t)
	result := execute(service, request)
	if result.Context == "" {
		t.Fatal(result)
	}
	request.Context = result.Context
	request.Method = "github.inspect"
	request.Host = "github.com"
	if _, ok := service.get(request); !ok {
		t.Fatal("missing context")
	}
	wrong := request
	wrong.Root += "/other"
	if _, ok := service.get(wrong); ok {
		t.Fatal("root crossed")
	}
	other, _ := fixture(t)
	if _, ok := other.get(request); ok {
		t.Fatal("connection crossed")
	}
	service.contexts[request.Context].touched = time.Now().Add(-contextIdle - time.Second)
	if _, ok := service.get(request); ok {
		t.Fatal("expired context")
	}
	request.Method = "github.begin"
	result = execute(service, request)
	request.Context = result.Context
	request.Method = "github.end"
	execute(service, request)
	if _, ok := service.get(request); ok {
		t.Fatal("ended context")
	}
	request.Method = "github.begin"
	for i := 0; i < maximumContexts; i++ {
		if result := execute(service, request); result.Context == "" {
			t.Fatal(i, result)
		}
	}
	if result := execute(service, request); result.Failure != "environmentUnavailable" {
		t.Fatal(result)
	}
}
func TestRunningGitCommandOutlivesEndedContext(t *testing.T) {
	t.Parallel()
	service, request := fixture(t)
	markers := t.TempDir()
	started, release := filepath.Join(markers, "started"), filepath.Join(markers, "release")
	hook := "#!/bin/sh\ntouch '" + started + "'\ni=0\nwhile [ ! -e '" + release + "' ] && [ $i -lt 500 ]; do sleep 0.01; i=$((i+1)); done\n"
	if err := os.WriteFile(filepath.Join(request.Root, ".git", "hooks", "pre-commit"), []byte(hook), 0o700); err != nil {
		t.Fatal(err)
	}
	for key, value := range map[string]string{"user.name": "Test", "user.email": "test@example.com"} {
		if err := exec.Command("git", "-C", request.Root, "config", key, value).Run(); err != nil {
			t.Fatal(err)
		}
	}
	request.Context = execute(service, request).Context
	commit := request
	commit.Method, commit.GitHubContext = "git.run", request.Context
	commit.Arguments = []string{"commit", "--allow-empty", "-m", "message"}
	commit.StdoutLimit, commit.StderrLimit = 4096, 4096
	done := make(chan remotegit.Result, 1)
	go func() {
		done <- service.Git(context.Background(), commit, nil, func(remotegit.Event) error { return nil })
	}()
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(2 * time.Millisecond) {
		if _, err := os.Stat(started); err == nil {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("hook did not start")
		}
	}
	request.Method = "github.end"
	execute(service, request)
	if err := os.WriteFile(release, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if result := <-done; result.ExitCode != 0 || result.Cancelled {
		t.Fatal(result)
	}
}
func TestCredentialPrecedenceIsolationAndStoredLogin(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	log := filepath.Join(root, "calls")
	script := "#!/bin/sh\nprintf called >> '" + log + "'\n[ -z \"$GH_TOKEN$GITHUB_TOKEN$GH_ENTERPRISE_TOKEN$GITHUB_ENTERPRISE_TOKEN$GH_DEBUG\" ] || exit 1\n[ \"$GH_CONFIG_DIR\" = custom ] || exit 2\nprintf stored-secret\\n"
	if err := os.WriteFile(filepath.Join(root, "gh"), []byte(script), 0700); err != nil {
		t.Fatal(err)
	}
	env := map[string]string{"PATH": root, "GH_TOKEN": "first", "GITHUB_TOKEN": "second", "GH_ENTERPRISE_TOKEN": "enterprise", "GH_CONFIG_DIR": "custom", "GH_DEBUG": "api"}
	w := &workflow{environment: env, tokens: map[string]string{}, root: root}
	for host, want := range map[string]string{"github.com": "first", "company.ghe.com": "first", "github.localhost": "first", "git.example.com": "enterprise"} {
		token, code := w.token(context.Background(), host)
		if code != "" || token != want {
			t.Fatal(host, code)
		}
	}
	if _, err := os.Stat(log); !os.IsNotExist(err) {
		t.Fatal("token used gh")
	}
	token, code := storedToken(context.Background(), env, root, "github.com")
	if code != "" || !strings.HasPrefix(token, "stored-secret") {
		t.Fatal(code)
	}
	env["GH_TOKEN"] = ""
	env["GITHUB_TOKEN"] = ""
	fresh := &workflow{environment: env, tokens: map[string]string{}, root: root}
	if _, code = fresh.token(context.Background(), "github.com"); code != "" {
		t.Fatal(code)
	}
	env["PATH"] = "/nonexistent"
	fresh = &workflow{environment: env, tokens: map[string]string{}, root: root}
	if _, code = fresh.token(context.Background(), "github.com"); code != "credentialExecutableMissing" {
		t.Fatal(code)
	}
}
func TestProtocolCannotSupplyPrivateSnapshot(t *testing.T) {
	t.Parallel()
	var request remotegit.Request
	if err := remotegit.Decode([]byte(`{"method":"github.begin","Snapshot":{"GH_TOKEN":"secret"}}`), &request); err == nil {
		t.Fatal("accepted private snapshot")
	}
	result := failure("authenticationRequired")
	data, _ := json.Marshal(result)
	if strings.Contains(string(data), "secret") {
		t.Fatal("credential leaked")
	}
}
func TestEnvironmentCaptureRunsRootHooksWithoutStartupOutput(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	root := t.TempDir()
	shell, err := exec.LookPath("bash")
	if err != nil {
		t.Skip("bash unavailable")
	}
	// Bash login on macOS may replace HOME, so use a wrapper to select a private
	// rc file while still exercising the actual interactive hook/capture script.
	wrapper := filepath.Join(home, "bash")
	rc := filepath.Join(home, "rc")
	if err = os.WriteFile(rc, []byte("echo noisy-startup\nexport PROMPT_COMMAND='export GH_TOKEN=fixture-root; unset GITHUB_TOKEN'\n"), 0600); err != nil {
		t.Fatal(err)
	}
	text := "#!/bin/sh\nshift; shift; exec '" + shell + "' --noprofile --rcfile '" + rc + "' -i \"$@\""
	if err = os.WriteFile(wrapper, []byte(text), 0700); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	env, err := captureEnvironment(ctx, root, wrapper, home, map[string]string{"HOME": home, "PATH": "/usr/bin:/bin", "GITHUB_TOKEN": "remove"})
	if err != nil {
		t.Fatal(err)
	}
	if env["PWD"] != root || env["GH_TOKEN"] != "fixture-root" || env["GITHUB_TOKEN"] != "" {
		t.Fatal("root hook/removal not captured")
	}
}
func TestPrivateProcessCancellationBoundedAndRedacted(t *testing.T) {
	t.Parallel()
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel()
	before := time.Now()
	_, err := privateProcess(ctx, "/bin/sh", []string{"-c", "echo secret >&2; sleep 30"}, map[string]string{"PATH": "/bin:/usr/bin"}, t.TempDir(), false, 1024)
	if err == nil || strings.Contains(err.Error(), "secret") || time.Since(before) > 3*time.Second {
		t.Fatal("cancellation/redaction failure", err)
	}
	_, err = privateProcess(context.Background(), "/bin/sh", []string{"-c", "yes secret"}, map[string]string{"PATH": "/bin:/usr/bin"}, t.TempDir(), false, 1024)
	if err == nil || strings.Contains(err.Error(), "secret") {
		t.Fatal("output bound failure", err)
	}
}

func TestSharedHTTPWireFixture(t *testing.T) {
	t.Parallel()
	data, err := os.ReadFile("../../testdata/protocol-v1/github-http.json")
	if err != nil {
		t.Fatal(err)
	}
	var request remotegit.Request
	if err = remotegit.Decode(data, &request); err != nil {
		t.Fatal(err)
	}
	if request.Method != "github.http" || request.Context != "opaque" || request.HTTPMethod != "POST" || request.Semantics != "read" || request.InputBytes != 2 || request.TimeoutMS != 15000 || request.ResponseLimit != 1048576 {
		t.Fatal("wire contract mismatch")
	}
	encoded, _ := json.Marshal(request)
	var roundtrip map[string]any
	var original map[string]any
	_ = json.Unmarshal(encoded, &roundtrip)
	_ = json.Unmarshal(data, &original)
	if len(roundtrip) != len(original) {
		t.Fatal("wire fields changed")
	}
	for key, value := range original {
		if roundtrip[key] != value {
			t.Fatal(key)
		}
	}
}
func TestInspectWireResolvesSSHWithoutRequiringStoredLogin(t *testing.T) {
	t.Parallel()
	service, request := fixture(t)
	tools := t.TempDir()
	ssh := "#!/bin/sh\nprintf 'hostname github.com\\n'\n"
	gh := "#!/bin/sh\n[ \"$4\" = github.com ] || [ \"$4\" = git.enterprise.example ] || exit 1\nprintf 'stored-secret\\n'\n"
	for name, script := range map[string]string{"ssh": ssh, "gh": gh} {
		if err := os.WriteFile(filepath.Join(tools, name), []byte(script), 0700); err != nil {
			t.Fatal(err)
		}
	}
	service.resolve = func(context.Context, string, map[string]string) (map[string]string, error) {
		return map[string]string{"PATH": tools, "GH_HOST": "configured.example"}, nil
	}
	request.Context = execute(service, request).Context
	request.Method = "github.inspect"
	for _, resolveSSH := range []bool{false, true} {
		request.ResolveSSH = resolveSSH
		request.Host = "github.com"
		if resolveSSH {
			request.Host = "github-alias"
		}
		encoded, _ := json.Marshal(request)
		var decoded remotegit.Request
		if err := remotegit.Decode(encoded, &decoded); err != nil {
			t.Fatal(err)
		}
		result := execute(service, decoded)
		if result.Hostname != "github.com" || result.HasStoredLogin == nil || *result.HasStoredLogin || result.ConfiguredHost != "configured.example" {
			t.Fatal(result)
		}
		encoded, _ = json.Marshal(result)
		var wire map[string]any
		if err := json.Unmarshal(encoded, &wire); err != nil {
			t.Fatal(err)
		}
		if wire["hostname"] != "github.com" || wire["hasStoredLogin"] != false || strings.Contains(string(encoded), "stored-secret") {
			t.Fatal("inspection wire mismatch")
		}
	}
}
func TestToolPathIgnoresRelativeAndEmptyEntries(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	if err := os.WriteFile(filepath.Join(root, "gh"), []byte("#!/bin/sh\nexit 0"), 0700); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{".", "", ":/missing", "./", root[1:]} {
		if got := executable("gh", map[string]string{"PATH": path}); got != "" {
			t.Fatal(path, got)
		}
	}
	if got := executable("gh", map[string]string{"PATH": ".:" + root}); got != filepath.Join(root, "gh") {
		t.Fatal(got)
	}
}

func TestSupportedDirectoryHooksCaptureIndependentRoots(t *testing.T) {
	t.Parallel()
	for _, name := range []string{"zsh", "fish"} {
		t.Run(name, func(t *testing.T) {
			shell, err := exec.LookPath(name)
			if err != nil {
				t.Skip("shell unavailable")
			}
			home := t.TempDir()
			root := t.TempDir()
			root, _ = filepath.EvalSymlinks(root)
			env := map[string]string{"HOME": home, "PATH": "/usr/bin:/bin", "ZDOTDIR": home, "XDG_CONFIG_HOME": home, "GITHUB_TOKEN": "remove"}
			if name == "zsh" {
				err = os.WriteFile(filepath.Join(home, ".zshrc"), []byte("ibudo_hook() { export GH_TOKEN=fixture-root; unset GITHUB_TOKEN; }; precmd_functions=(ibudo_hook)\n"), 0600)
			} else {
				err = os.MkdirAll(filepath.Join(home, "fish"), 0700)
				if err == nil {
					err = os.WriteFile(filepath.Join(home, "fish/config.fish"), []byte("function ibudo_hook --on-event fish_prompt\nset -gx GH_TOKEN fixture-root\nset -e GITHUB_TOKEN\nend\n"), 0600)
				}
			}
			if err != nil {
				t.Fatal(err)
			}
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			captured, err := captureEnvironment(ctx, root, shell, home, env)
			if err != nil {
				t.Fatal(err)
			}
			if captured["GH_TOKEN"] != "fixture-root" || captured["GITHUB_TOKEN"] != "" || captured["PWD"] != root {
				t.Fatal("directory hook capture mismatch")
			}
			if env["GITHUB_TOKEN"] != "remove" || env["GH_TOKEN"] != "" {
				t.Fatal("baseline mutated")
			}
		})
	}
}

func TestAuthenticatedSessionPreservesCustomKeyringBus(t *testing.T) {
	const bus = "unix:path=/run/user/1000/ibudo-test-bus"
	t.Setenv("DBUS_SESSION_BUS_ADDRESS", bus)
	t.Setenv("IBUDO_UNRELATED_SESSION_VALUE", "excluded")
	service, request := fixture(t)
	// The baseline belongs to this authenticated helper session, even when the
	// ambient process changes before a workflow begins.
	t.Setenv("DBUS_SESSION_BUS_ADDRESS", "unix:path=/different-session")
	service.resolve = func(_ context.Context, _ string, baseline map[string]string) (map[string]string, error) {
		if baseline["DBUS_SESSION_BUS_ADDRESS"] != bus || baseline["IBUDO_UNRELATED_SESSION_VALUE"] != "" {
			t.Error("session baseline mismatch")
		}
		return copyEnvironment(baseline), nil
	}
	result := execute(service, request)
	if result.Context == "" {
		t.Fatal(result)
	}
	request.Context = result.Context
	w, ok := service.get(request)
	if !ok || w.environment["DBUS_SESSION_BUS_ADDRESS"] != bus {
		t.Fatal("custom keyring bus lost")
	}
	tools := t.TempDir()
	script := "#!/bin/sh\n[ \"$DBUS_SESSION_BUS_ADDRESS\" = \"" + bus + "\" ] || exit 1\nprintf 'fixture-secret\\n'\n"
	if err := os.WriteFile(filepath.Join(tools, "gh"), []byte(script), 0700); err != nil {
		t.Fatal(err)
	}
	environment := copyEnvironment(w.environment)
	environment["PATH"] = tools
	if _, code := storedToken(context.Background(), environment, w.root, "github.com"); code != "" {
		t.Fatal("stored-login adapter lost session bus", code)
	}
}

func TestTokenInspectionSkipsSlowStoredLoginForKnownHosts(t *testing.T) {
	t.Parallel()
	service, request := fixture(t)
	tools := t.TempDir()
	marker := filepath.Join(tools, "gh-called")
	gh := "#!/bin/sh\n: > '" + marker + "'\n/bin/sleep 30\n"
	ssh := "#!/bin/sh\nprintf 'hostname github.com\\n'\n"
	for name, script := range map[string]string{"gh": gh, "ssh": ssh} {
		if err := os.WriteFile(filepath.Join(tools, name), []byte(script), 0700); err != nil {
			t.Fatal(err)
		}
	}
	service.resolve = func(context.Context, string, map[string]string) (map[string]string, error) {
		return map[string]string{"PATH": tools, "GH_TOKEN": "synthetic", "GH_HOST": "enterprise.example"}, nil
	}
	request.Context = execute(service, request).Context
	request.Method = "github.inspect"
	for _, host := range []string{"github.com", "company.ghe.com", "enterprise.example", "github-alias"} {
		request.Host = host
		request.ResolveSSH = host == "github-alias"
		before := time.Now()
		result := execute(service, request)
		if result.Failure != "" || result.Hostname == "" || time.Since(before) > time.Second {
			t.Fatal("known-host inspection depended on keyring", result)
		}
	}
	if _, err := os.Stat(marker); !os.IsNotExist(err) {
		t.Fatal("known-host inspection invoked gh")
	}
	request.Host = "unknown.example"
	request.ResolveSSH = false
	result := execute(service, request)
	if result.Failure != "" || result.Hostname != "unknown.example" || result.HasStoredLogin == nil || *result.HasStoredLogin {
		t.Fatal("failed optional login probe lost hostname", result)
	}
	if _, ok := service.get(request); !ok {
		t.Fatal("optional keyring probe expired workflow")
	}
}

func TestUnknownEnterpriseInspectionUsesStoredLogin(t *testing.T) {
	t.Parallel()
	service, request := fixture(t)
	service.storedLoginProbeWait = 30 * time.Second // a loaded machine must not expire the probe
	tools := t.TempDir()
	if err := os.WriteFile(filepath.Join(tools, "gh"), []byte("#!/bin/sh\n[ \"$4\" = git.enterprise.example ] || exit 1\nprintf 'stored-secret\\n'\n"), 0700); err != nil {
		t.Fatal(err)
	}
	service.resolve = func(context.Context, string, map[string]string) (map[string]string, error) {
		return map[string]string{"PATH": tools}, nil
	}
	request.Context = execute(service, request).Context
	request.Method = "github.inspect"
	request.Host = "git.enterprise.example"
	result := execute(service, request)
	if result.Failure != "" || result.Hostname != request.Host || result.HasStoredLogin == nil || !*result.HasStoredLogin {
		t.Fatal(result)
	}
}

func TestWorkflowBaselineProviderRefreshesWithoutInheritedSecrets(t *testing.T) {
	service, request := fixture(t)
	t.Setenv("GH_TOKEN", "inherited-must-not-leak")
	calls := 0
	service.baselineProvider = func(context.Context) (map[string]string, error) {
		calls++
		return map[string]string{"PATH": "/usr/bin:/bin", "GH_TOKEN": strings.Repeat("x", calls)}, nil
	}
	service.resolve = func(_ context.Context, _ string, baseline map[string]string) (map[string]string, error) {
		if baseline["GH_TOKEN"] != strings.Repeat("x", calls) {
			t.Fatal("stale or inherited baseline")
		}
		return copyEnvironment(baseline), nil
	}
	now := time.Now()
	service.network.now = func() time.Time { return now }
	first := execute(service, request)
	// Within the TTL a workflow reuses the captured environment; once it lapses the
	// session inputs are read anew.
	now = now.Add(networkEnvironmentTTL + time.Second)
	second := execute(service, request)
	if first.Context == "" || second.Context == "" || calls != 2 {
		t.Fatal("provider not refreshed")
	}
	if service.contexts[first.Context].environment["GH_TOKEN"] != "x" || service.contexts[second.Context].environment["GH_TOKEN"] != "xx" {
		t.Fatal("workflow environment changed")
	}
}
