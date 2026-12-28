package server

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/creack/pty"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/vt"
)

// modernBash is a Bash with prompt mark support. A stock Mac only has Apple's Bash 3.2.
func modernBash(t *testing.T) string {
	t.Helper()
	path, err := exec.LookPath("bash")
	if err != nil {
		t.Skip("bash unavailable")
	}
	if exec.Command(path, "-c", "((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1] >= 404))").Run() != nil {
		t.Skip("requires Bash 4.4 or newer")
	}
	return path
}

func bundledShellIntegration(t *testing.T) string {
	t.Helper()
	resources, err := filepath.Abs(filepath.Join("..", "..", "..", "Ibudo"))
	if err != nil {
		t.Fatal(err)
	}
	return resources
}

func publishPolicy(t *testing.T, h *hostServices, policy map[string]any) {
	t.Helper()
	policy["version"] = 1
	payload, err := json.Marshal(policy)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	response := h.execute(ctx, hostapi.Request{Version: 1, ID: "set", Identity: &h.identity,
		Method: "terminal.policy.set", Payload: payload})
	if response.Error != nil {
		t.Fatal(response.Error)
	}
}

func TestShellIntegrationFollowsTheLaunchedShell(t *testing.T) {
	dir := t.TempDir()
	h, err := newHostServices(dir, "epoch")
	if err != nil {
		t.Fatal(err)
	}
	resources := bundledShellIntegration(t)
	s := &server{host: h, resourcesRoot: resources}
	// Launch rules only look at the path, so an empty executable stands in for a modern Bash.
	bash := filepath.Join(dir, "bash")
	if err := os.WriteFile(bash, nil, 0700); err != nil {
		t.Fatal(err)
	}
	appleLink := filepath.Join(t.TempDir(), "bash")
	if err := os.Symlink("/bin/bash", appleLink); err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", dir)
	t.Setenv("PATH", dir+":/usr/bin:/bin")
	t.Setenv("ZDOTDIR", "")
	t.Setenv("ENV", "/user/env")
	shell := func(value string) map[string]any { return map[string]any{"kind": "shell", "value": value} }
	direct := func(arguments ...string) map[string]any {
		return map[string]any{"kind": "direct", "arguments": arguments}
	}
	wrapped := func(value string) []string {
		return []string{"/bin/bash", "--noprofile", "--norc", "-c", "exec -l " + value}
	}
	script := filepath.Join(resources, "shell-integration", "bash", "ibudo.bash")
	for _, tc := range []struct {
		name        string
		policy      map[string]any
		args        []string
		integration string
	}{
		{"bash command under a zsh SHELL", map[string]any{"shell": "/bin/zsh", "command": shell(bash)}, wrapped(bash + " --posix"), "bash"},
		{"bash found on PATH", map[string]any{"shell": "/bin/zsh", "command": shell("bash")}, wrapped("bash --posix"), "bash"},
		{"bash login options", map[string]any{"shell": bash, "command": shell(bash + " -l -i")}, wrapped(bash + " --posix -l -i"), "bash"},
		{"bash combined login options", map[string]any{"shell": bash, "command": shell(bash + " -il")}, wrapped(bash + " --posix -il"), "bash"},
		{"direct bash combined login options", map[string]any{"shell": bash, "command": direct(bash, "-li")}, []string{bash, "--posix", "-li"}, "bash"},
		{"direct login bash", map[string]any{"shell": bash, "command": direct(bash, "--login")}, []string{bash, "--posix", "--login"}, "bash"},
		{"bash without a command", map[string]any{"shell": bash, "arguments": []string{"-i"}}, []string{"-bash", "--posix", "-i"}, "bash"},
		{"zsh command under a bash SHELL", map[string]any{"shell": bash, "command": shell("/bin/zsh")}, wrapped("/bin/zsh"), "zsh"},
		{"another program under a zsh SHELL", map[string]any{"shell": "/bin/zsh", "command": shell("tmux new")}, wrapped("tmux new"), "zsh"},
		{"apple bash", map[string]any{"shell": "/bin/bash", "command": shell("/bin/bash")}, wrapped("/bin/bash"), ""},
		{"link to apple bash", map[string]any{"shell": appleLink, "command": shell(appleLink)}, wrapped(appleLink), ""},
		{"bash with its own options", map[string]any{"shell": bash, "command": shell(bash + " --norc")}, wrapped(bash + " --norc"), ""},
		{"bash in a shell expression", map[string]any{"shell": bash, "command": shell(bash + " -l; true")}, wrapped(bash + " -l; true"), ""},
		{"direct bash without login", map[string]any{"shell": bash, "command": direct(bash)}, []string{bash}, ""},
		{"turned off", map[string]any{"shell": bash, "command": shell(bash), "shellIntegration": false}, wrapped(bash), ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if _, ok := tc.policy["shellIntegration"]; !ok {
				tc.policy["shellIntegration"] = true
			}
			publishPolicy(t, h, tc.policy)
			cmd, err := s.prepareTerminalLaunch(&request{HostDefaults: true})
			if err != nil {
				t.Fatal(err)
			}
			if !slices.Equal(cmd.Args, tc.args) {
				t.Errorf("args = %q, want %q", cmd.Args, tc.args)
			}
			for entry, want := range map[string]bool{
				"ENV=" + script:            tc.integration == "bash",
				"IBUDO_BASH_INJECT=1":      tc.integration == "bash",
				"IBUDO_BASH_ENV=/user/env": tc.integration == "bash",
				"ENV=/user/env":            tc.integration != "bash",
				"ZDOTDIR=" + filepath.Join(resources, "shell-integration", "zsh"): tc.integration == "zsh",
			} {
				if slices.Contains(cmd.Env, entry) != want {
					t.Errorf("environment has %s = %v, want %v", entry, !want, want)
				}
			}
		})
	}
}

func TestBashIntegrationReportsDirectoryAndPrompt(t *testing.T) {
	bash := modernBash(t)
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", home)
	if err := os.WriteFile(filepath.Join(home, ".bash_profile"), []byte("PS1='ready> '\n"), 0600); err != nil {
		t.Fatal(err)
	}
	s := testServer(t)
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	s.host, h.owner, s.resourcesRoot = h, s, bundledShellIntegration(t)
	publishPolicy(t, h, map[string]any{"shell": "/bin/zsh", "shellIntegration": true,
		"command": map[string]any{"kind": "shell", "value": bash}})
	c := connectTest(t, s)
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "bash", HostDefaults: true, CWD: home, Cols: 80, Rows: 24})
	c.kind(t, "snapshot")
	waitFor := func(directory string, atPrompt bool) {
		t.Helper()
		s.mu.Lock()
		terminal := s.terminals["bash"]
		s.mu.Unlock()
		var cwd string
		var observed *vt.Context
		for deadline := time.Now().Add(10 * time.Second); time.Now().Before(deadline); time.Sleep(5 * time.Millisecond) {
			terminal.mu.Lock()
			observed, err = terminal.emu.Context()
			cwd = terminal.metadata.CWD
			terminal.mu.Unlock()
			if err != nil {
				t.Fatal(err)
			}
			if observed.AtPrompt == atPrompt && uploadReportedPath(cwd) == directory {
				return
			}
		}
		t.Fatalf("directory=%q atPrompt=%v, want %q %v; screen=%q", cwd, observed.AtPrompt, directory, atPrompt, observed.Text)
	}
	go func() {
		for {
			var e event
			if c.decoder.Decode(&e) != nil {
				return
			}
		}
	}()
	waitFor(home, true)
	c.send(t, request{Op: "input", Data: []byte("cd /usr/lib\r")})
	waitFor("/usr/lib", true)
	c.send(t, request{Op: "input", Data: []byte("read -r _\r")})
	waitFor("/usr/lib", false)
	c.send(t, request{Op: "input", Data: []byte("\r")})
	waitFor("/usr/lib", true)
}

// hangUpAfter ends a stuck session. Killing the whole session also ends nested shells, which would
// otherwise keep the terminal open and block the reader.
func hangUpAfter(master *os.File, cmd *exec.Cmd, limit time.Duration) *time.Timer {
	return time.AfterFunc(limit, func() {
		if group := ttyForegroundGroup(master); group > 0 {
			syscall.Kill(-group, syscall.SIGKILL)
		}
		cmd.Process.Kill()
	})
}

// bashSession runs lines in a login Bash on a terminal and returns its output. Integrated
// sessions start the way the server starts them.
func bashSession(t *testing.T, bash, home string, integrated bool, extra []string, lines ...string) string {
	t.Helper()
	cmd := exec.Command(bash)
	cmd.Args = []string{"-bash"}
	cmd.Dir = home
	cmd.Env = append([]string{"HOME=" + home, "PATH=" + filepath.Dir(bash) + ":/usr/bin:/bin", "TERM=xterm-256color"}, extra...)
	if integrated {
		cmd.Args = append(cmd.Args, "--posix")
		cmd.Env = append(cmd.Env, "IBUDO_BASH_INJECT=1",
			"ENV="+filepath.Join(bundledShellIntegration(t), "shell-integration", "bash", "ibudo.bash"))
	}
	master, err := pty.StartWithSize(cmd, &pty.Winsize{Rows: 24, Cols: 200})
	if err != nil {
		t.Fatal(err)
	}
	defer master.Close()
	defer hangUpAfter(master, cmd, 10*time.Second).Stop()
	if _, err := master.WriteString(strings.Join(lines, "\r") + "\r"); err != nil {
		t.Fatal(err)
	}
	var output strings.Builder
	buffer := make([]byte, 4096)
	for {
		n, err := master.Read(buffer)
		output.Write(buffer[:n])
		if err != nil {
			break
		}
	}
	cmd.Wait()
	return output.String()
}

func TestBashIntegrationKeepsNativeLoginStartup(t *testing.T) {
	t.Parallel()
	bash := modernBash(t)
	state := func(integrated bool, extra ...string) string {
		home := t.TempDir()
		for name, body := range map[string]string{
			".bash_profile": "echo first-profile >> \"$HOME/log\"\nshopt login_shell >> \"$HOME/log\"\n",
			".profile":      "echo wrong-profile >> \"$HOME/log\"\n",
			".bash_logout":  "echo logout >> \"$HOME/log\"\n",
		} {
			if err := os.WriteFile(filepath.Join(home, name), []byte(body), 0600); err != nil {
				t.Fatal(err)
			}
		}
		bashSession(t, bash, home, integrated, extra,
			`{ shopt; set -o; echo "$PATH|${HISTFILE#"$HOME"}|$MAILCHECK|${ENV-unset}|${POSIXLY_CORRECT-unset}"; declare -p HISTFILE MAILCHECK | sed "s#$HOME##"; env | cut -d= -f1 | sort; compgen -v | grep IBUDO_; } >> "$HOME/log" 2>&1`,
			"trap 'echo trapped >> \"$HOME/log\"' EXIT", "exit 7")
		log, err := os.ReadFile(filepath.Join(home, "log"))
		if err != nil {
			t.Fatal(err)
		}
		return strings.ReplaceAll(string(log), home, "HOME")
	}
	for name, extra := range map[string][]string{
		"defaults":  nil,
		"inherited": {"HISTFILE=/dev/null", "MAILCHECK=5"},
	} {
		t.Run(name, func(t *testing.T) {
			native, integrated := state(false, extra...), state(true, extra...)
			if native != integrated {
				t.Fatalf("startup differs\nnative:\n%s\nintegrated:\n%s", native, integrated)
			}
			for _, want := range []string{"first-profile", "login_shell", "logout", "trapped"} {
				if !strings.Contains(native, want) {
					t.Fatalf("missing %q in %s", want, native)
				}
			}
		})
	}
	t.Run("user ENV", func(t *testing.T) {
		home := t.TempDir()
		output := bashSession(t, bash, home, true, []string{"IBUDO_BASH_ENV=/user/env"}, `echo "ENV<$ENV>"`, "exit")
		if !strings.Contains(output, "ENV</user/env>") {
			t.Fatalf("ENV was not restored: %q", output)
		}
	})
}

func TestBashIntegrationKeepsUserPromptHooks(t *testing.T) {
	t.Parallel()
	bash := modernBash(t)
	preexec, err := filepath.Abs(filepath.Join("..", "..", "..", "vendor", "libghostty-spm", "Sources", "GhosttyTerminal",
		"Resources", "Ghostty", "shell-integration", "bash", "bash-preexec.sh"))
	if err != nil {
		t.Fatal(err)
	}
	const prompt = "\x1b]133;A;cl=line;redraw=last\a"
	for _, tc := range []struct {
		name, profile string
		lines, want   []string
		reject        string
	}{
		{"string that rebuilds PS1", `PROMPT_COMMAND='PS1="dyn> "'`, []string{"echo RUN"},
			[]string{prompt, "\x1b]133;P;k=i\adyn> \x1b]133;B\a", "\x1b]133;A;redraw=1\a\x1b]133;C\aRUN\r\n"}, ""},
		{"array", `PROMPT_COMMAND=('echo ONE' 'echo TWO')`, []string{"true"}, []string{"ONE\r\nTWO\r\n", prompt}, ""},
		{"exit status", `PROMPT_COMMAND='echo "LAST=$?"'`, []string{"(exit 3)"}, []string{"LAST=3", "\x1b]133;D;3\a"}, ""},
		{"pipe status", `PROMPT_COMMAND='echo "PIPE=${PIPESTATUS[*]}"'`, []string{"false | true"}, []string{"PIPE=1 0\r", "\x1b]133;D;0\a"}, ""},
		{"startup status", "false", []string{"echo FIRST=$?"}, []string{"FIRST=1"}, ""},
		{"command timer", "trap 'count=$((count + 1))' DEBUG\nPROMPT_COMMAND='count=0'", []string{"echo COUNT=$count"},
			[]string{"COUNT=1\r"}, ""},
		// Two of ours: the command itself and the one call after the user's text.
		{"DEBUG trap set in the prompt command", "PROMPT_COMMAND=\"count=0; trap 'count=\\$((count + 1))' DEBUG\"", []string{"echo COUNT=$count"},
			[]string{"COUNT=2\r"}, ""},
		{"DEBUG trap that skips the prompt", "PROMPT_COMMAND=:\nlog() { [ \"$BASH_COMMAND\" = \"$PROMPT_COMMAND\" ] || echo \"LOG<$BASH_COMMAND>\"; }\ntrap log DEBUG",
			[]string{"echo RUN"}, []string{"LOG<echo RUN>"}, "LOG<\""},
		{"inherited wrapped hook", `PROMPT_COMMAND='"${_ibudo_run-eval}" '\''echo ONCE'\'`, []string{"true"},
			[]string{"ONCE\r\n\x1b[=0u\x1b]133;D;0\a"}, prompt + "\x1b[=0u"},
		{"nounset and errexit", "set -eu\ntrap 'echo ERRTRAP' ERR", []string{"false || true", "echo STILL_$((1 + 1))"},
			[]string{"STILL_2"}, "ERRTRAP\r"},
		{"bash-preexec", ". '" + preexec + "'\npreexec() { echo \"PRE<$1>\"; }", []string{"echo one", "echo two"},
			[]string{"PRE<echo one>", "PRE<echo two>", "\x1b]133;C\a"}, ""},
		{"exported to a nested shell", "export PROMPT_COMMAND='echo USER_HOOK'", []string{"bash --norc -i", "echo NESTED_$((1 + 1))", "exit"},
			[]string{"NESTED_2"}, "command not found"},
		{"exported PS1 in a nested shell", "export PS1", []string{"bash --norc -i", "echo NESTED_$((1 + 1))", "exit"},
			[]string{"\x1b]133;C\aNESTED_2"}, ""},
		{"own PS0", "PS0='[start] '", []string{"echo RUN"}, []string{"\x1b]133;C\a[start] RUN"}, ""},
		{"allexport", "set -a", []string{"env | grep -c _ibudo_ | sed s/^/LEAKED=/"}, []string{"LEAKED=0"}, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			home := t.TempDir()
			if err := os.WriteFile(filepath.Join(home, ".bash_profile"), []byte("PS1='p> '\n"+tc.profile+"\n"), 0600); err != nil {
				t.Fatal(err)
			}
			output := bashSession(t, bash, home, true, nil, append(tc.lines, "exit")...)
			for _, want := range tc.want {
				if !strings.Contains(output, want) {
					t.Errorf("missing %q in %q", want, output)
				}
			}
			if tc.reject != "" && strings.Contains(output, tc.reject) {
				t.Errorf("found %q in %q", tc.reject, output)
			}
		})
	}
}

// Bash redraws only the last prompt line after a resize, so the terminal must not erase the others.
func TestBashIntegrationKeepsPromptLinesOnResize(t *testing.T) {
	t.Parallel()
	bash := modernBash(t)
	t.Run("prompt", func(t *testing.T) { t.Parallel(); checkBashPromptResize(t, bash) })
	t.Run("nested shell with an exported PS1", func(t *testing.T) {
		t.Parallel()
		checkBashPromptResize(t, bash, "export PS1", "'"+bash+"' --norc -i")
	})
}

func checkBashPromptResize(t *testing.T, bash string, lines ...string) {
	t.Helper()
	home := t.TempDir()
	if err := os.WriteFile(filepath.Join(home, ".bash_profile"), []byte(`PS1='HEADER\nINPUT> '`+"\n"), 0600); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command(bash)
	cmd.Args = []string{"-bash", "--posix"}
	cmd.Env = []string{"HOME=" + home, "PATH=/usr/bin:/bin", "TERM=xterm-256color", "IBUDO_BASH_INJECT=1",
		"ENV=" + filepath.Join(bundledShellIntegration(t), "shell-integration", "bash", "ibudo.bash")}
	master, err := pty.StartWithSize(cmd, &pty.Winsize{Rows: 12, Cols: 60})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { cmd.Process.Kill(); master.Close(); cmd.Wait() }()
	emulator, err := vt.New(60, 12, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer emulator.Close()
	// The app's Ghostty assumes shells redraw the whole prompt; the headless emulator does not.
	emulator.Write([]byte("\x1b]133;A;redraw=1\a\x1b]133;D\a\r"))
	readUntil := func(mark string) {
		t.Helper()
		defer hangUpAfter(master, cmd, 10*time.Second).Stop()
		var seen []byte
		buffer := make([]byte, 4096)
		for !strings.Contains(string(seen), mark) {
			n, err := master.Read(buffer)
			if err != nil {
				t.Fatalf("waiting for %q: %v in %q", mark, err, seen)
			}
			emulator.Write(buffer[:n])
			seen = append(seen, buffer[:n]...)
		}
	}
	readUntil("INPUT> \x1b]133;B\a")
	for _, line := range lines {
		if _, err := master.Write([]byte(line + "\n")); err != nil {
			t.Fatal(err)
		}
		readUntil("INPUT> \x1b]133;B\a")
	}
	prompts := 1 + len(lines)
	for _, cols := range []int{40, 70} {
		emulator.Resize(cols, 12, 8, 16)
		if err := pty.Setsize(master, &pty.Winsize{Rows: 12, Cols: uint16(cols)}); err != nil {
			t.Fatal(err)
		}
		readUntil("INPUT> ")
		text, err := emulator.VisibleText()
		if err != nil {
			t.Fatal(err)
		}
		if got := string(text); strings.Count(got, "HEADER") != prompts || strings.Count(got, "INPUT>") != prompts {
			t.Fatalf("%d columns: %q", cols, got)
		}
	}
}
