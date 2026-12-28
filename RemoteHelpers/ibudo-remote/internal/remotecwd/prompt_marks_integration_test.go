package remotecwd

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// ptySpawn runs its arguments on a pseudo-terminal. Ending the copy loop at end-of-file keeps
// Xcode's Python 3.9, the stock python3 on macOS, from blocking forever in select([]).
const ptySpawn = `import os, pty, sys
def read(fd):
    data = os.read(fd, 1024)
    if not data:
        raise OSError
    return data
pty.spawn(sys.argv[1:], read)`

func TestBashHookMarksPromptAndCommandWhilePreservingUserHooks(t *testing.T) {
	t.Parallel()
	requirePromptMarkBash(t)
	for name, userHook := range map[string]string{
		"string": `PROMPT_COMMAND='printf USER_HOOK; PS1="rebuilt\$ "'`,
		"array":  `PROMPT_COMMAND=('printf USER_HOOK' 'PS1="rebuilt\$ "')`,
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			directory := t.TempDir()
			reporter, _ := reporterFixture(t, directory)
			script, err := RenderScript(Bash, reporter)
			if err != nil {
				t.Fatal(err)
			}
			scriptPath := filepath.Join(directory, "ibudo.bash")
			rcfile := filepath.Join(directory, "bashrc")
			if err := os.WriteFile(scriptPath, script, 0600); err != nil {
				t.Fatal(err)
			}
			// Sourced twice under allexport to prove the marks are not stacked or exported.
			rc := "set -a\n" + userHook + "\nexport -n PROMPT_COMMAND\nIBUDO_REMOTE_CWD_CHANNEL=private-channel\n. '" + scriptPath + "'\n. '" + scriptPath + "'\n"
			if err := os.WriteFile(rcfile, []byte(rc), 0600); err != nil {
				t.Fatal(err)
			}
			command := exec.Command("bash", "--noprofile", "--rcfile", rcfile, "-i")
			command.Env = []string{"HOME=" + directory, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
			command.Stdin = strings.NewReader("echo RUN_MARK\nenv | grep -E 'PROMPT_COMMAND|__ibudo' | sed 's/^/LEAK''ED /'\n")
			output, err := command.CombinedOutput()
			if err != nil {
				t.Fatalf("bash: %v: %q", err, output)
			}
			prompt := "USER_HOOK\x1b]133;A;redraw=last\a\x1b]133;P;k=i\arebuilt$ \x1b]133;B\a"
			if got := string(output); !strings.Contains(got, prompt+"echo RUN_MARK\n\x1b]133;C\aRUN_MARK\n"+strings.Replace(prompt, "\x1b]133;A", "\x1b]133;D;0\a\x1b]133;A", 1)) ||
				strings.Count(got, "133;D") != 2 ||
				strings.Count(got, "133;A;redraw=last") != 3 || strings.Count(got, "133;P") != 3 || strings.Count(got, "133;C") != 2 ||
				strings.Contains(got, "LEAKED ") {
				t.Fatalf("output=%q", got)
			}
		})
	}
}

func TestBashHookInstallsUnderNounsetWithoutPromptCommand(t *testing.T) {
	t.Parallel()
	requirePromptMarkBash(t)
	directory := t.TempDir()
	reporter, _ := reporterFixture(t, directory)
	script, err := RenderScript(Bash, reporter)
	if err != nil {
		t.Fatal(err)
	}
	scriptPath := filepath.Join(directory, "ibudo.bash")
	rcfile := filepath.Join(directory, "bashrc")
	if err := os.WriteFile(scriptPath, script, 0600); err != nil {
		t.Fatal(err)
	}
	rc := "set -u\nunset -v PROMPT_COMMAND\n. '" + scriptPath + "'\n"
	if err := os.WriteFile(rcfile, []byte(rc), 0600); err != nil {
		t.Fatal(err)
	}
	command := exec.Command("bash", "--noprofile", "--rcfile", rcfile, "-i")
	command.Env = []string{"HOME=" + directory, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
	command.Stdin = strings.NewReader("echo RUN_MARK\ncase $- in *u*) echo NOUNSET_KEPT ;; esac\n")
	output, err := command.CombinedOutput()
	if err != nil {
		t.Fatalf("bash: %v: %q", err, output)
	}
	if got := string(output); strings.Contains(got, "unbound variable") || !strings.Contains(got, "\x1b]133;C\aRUN_MARK\n") ||
		!strings.Contains(got, "NOUNSET_KEPT") {
		t.Fatalf("output=%q", got)
	}
}

// bash-preexec only runs under a terminal, so these sessions get a pty.
func TestBashHookKeepsBashPreexecFiringForTheNextCommand(t *testing.T) {
	t.Parallel()
	requirePromptMarkBash(t)
	if _, err := exec.LookPath("python3"); err != nil {
		t.Skip("python3 unavailable")
	}
	preexec, err := filepath.Abs("../../../../vendor/libghostty-spm/Sources/GhosttyTerminal/Resources/Ghostty/shell-integration/bash/bash-preexec.sh")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(preexec); err != nil {
		t.Fatalf("vendored bash-preexec fixture: %v", err)
	}
	for name, sourcedAfter := range map[string]string{
		// Sourced from startup files: bash-preexec's install string is still pending.
		"pending install": "",
		// Sourced after the first prompt installed bash-preexec.
		"installed": "true",
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			directory := t.TempDir()
			reporter, _ := reporterFixture(t, directory)
			script, err := RenderScript(Bash, reporter)
			if err != nil {
				t.Fatal(err)
			}
			scriptPath := filepath.Join(directory, "ibudo.bash")
			rcfile := filepath.Join(directory, "bashrc")
			if err := os.WriteFile(scriptPath, script, 0600); err != nil {
				t.Fatal(err)
			}
			rc := fmt.Sprintf("PROMPT_COMMAND='PS1=\"rebuilt\\$ \"'\npreexec() { printf 'PREEXEC<%%s>\\n' \"$1\"; }\n. '%s'\n", preexec)
			input := "echo one\necho two\nexit\n"
			if sourcedAfter == "" {
				rc += ". '" + scriptPath + "'\n"
			} else {
				input = ". '" + scriptPath + "'\n" + input
			}
			if err := os.WriteFile(rcfile, []byte(rc), 0600); err != nil {
				t.Fatal(err)
			}
			command := exec.Command("python3", "-c", ptySpawn, "bash", "--noprofile", "--rcfile", rcfile, "-i")
			command.Env = []string{"HOME=" + directory, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
			command.Stdin = strings.NewReader(input)
			output, err := command.CombinedOutput()
			if err != nil {
				t.Fatalf("bash: %v: %q", err, output)
			}
			got := string(output)
			for _, want := range []string{"PREEXEC<echo one>", "PREEXEC<echo two>", "\x1b]133;A;redraw=last\a\x1b]133;P;k=i\arebuilt$ \x1b]133;B\a", "\x1b]133;C\a"} {
				if !strings.Contains(got, want) {
					t.Fatalf("missing %q in output=%q", want, got)
				}
			}
		})
	}
}

func requirePromptMarkBash(t *testing.T) {
	t.Helper()
	version, err := exec.Command("bash", "-c", `printf '%s' "$(( BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1] ))"`).Output()
	if err != nil {
		t.Skip("bash unavailable")
	}
	number := 0
	if _, err := fmt.Sscan(string(version), &number); err != nil || number < 404 {
		t.Skipf("prompt marks require Bash 4.4, found %s", version)
	}
}

// zle only runs on a terminal, so these sessions get a pty. The user hook
// rebuilds a two-line PROMPT on every precmd, like oh-my-zsh or kali themes.
func TestZshHookMarksPromptAndCommandWhilePreservingUserHooks(t *testing.T) {
	t.Parallel()
	requirePromptMarkZsh(t)
	marks := "\x1b]133;A;cl=line;redraw=1\atop\n\x1b]133;P;k=s\arebuilt> \x1b]133;B\a"
	wrapped := "USER_HOOK\x1b]133;D;0\a" + marks
	for name, test := range map[string]struct {
		registerFirst bool
		firstPrompt   string
	}{
		// Managed sessions source the hook from .zlogin, after .zshrc registered the theme.
		"registered before": {true, "USER_HOOK" + marks},
		// A hook registered later is wrapped from the second prompt; zle repairs the first.
		"registered after": {false, "USER_HOOKtop\nrebuilt> \x1b]133;P;k=i\a\x1b]133;B\a"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			userHook := "user_precmd() { print -n USER_HOOK; PROMPT=$'top\\nrebuilt> '; }\nprecmd_functions+=(user_precmd)\n"
			// Sourced twice under allexport and nounset to prove the marks are not
			// stacked, exported, or changing the user's options.
			before, after := "set -a -u\n", userHook
			if test.registerFirst {
				before, after = "set -a -u\n"+userHook, ""
			}
			got := runZshPromptSession(t, before, after, "echo RUN_MARK\ntypeset +x | grep -c __ibudo_prompt\n[[ -o allexport && -o nounset ]] && echo OPTIONS_KEPT\nexit\n")
			if !strings.Contains(got, test.firstPrompt+"echo RUN_MARK\n\x1b]133;C\aRUN_MARK\n"+wrapped) ||
				strings.Count(got, "133;B") != 4 || strings.Count(got, "133;C") != 4 ||
				!strings.Contains(got, "\x1b]133;C\a0\n") || !strings.Contains(got, "OPTIONS_KEPT") {
				t.Fatalf("output=%q", got)
			}
		})
	}
}

// powerlevel10k moves its precmd to the end of precmd_functions on every
// prompt; the marks must still wrap the PROMPT it rebuilds from then on.
func TestZshHookStaysLastBehindThemesThatReorderEveryPrompt(t *testing.T) {
	t.Parallel()
	requirePromptMarkZsh(t)
	theme := "theme_precmd() { precmd_functions=(${precmd_functions:#theme_precmd} theme_precmd); print -n USER_HOOK; PROMPT=$'top\\nrebuilt> '; }\nprecmd_functions+=(theme_precmd)\n"
	// Ctrl-L on prompt 3 makes zle redraw it from PS1.
	got := runZshPromptSession(t, theme, "", "echo one\necho two\n\x0cecho three\nexit\n")
	wrapped := "\x1b]133;A;cl=line;redraw=1\atop\n\x1b]133;P;k=s\arebuilt> \x1b]133;B\a"
	ended := "USER_HOOK\x1b]133;D;0\a" + wrapped
	if !strings.Contains(got, "two\n"+ended+"\f"+wrapped+"echo three\n") || !strings.Contains(got, "three\n"+ended+"exit\n") ||
		strings.Count(got, wrapped) != 5 || strings.Contains(got, "133;P;k=i") {
		t.Fatalf("output=%q", got)
	}
}

func requirePromptMarkZsh(t *testing.T) {
	t.Helper()
	if _, err := exec.LookPath("zsh"); err != nil {
		t.Skip("zsh unavailable")
	}
	// zle only runs on a terminal, so these sessions get a pty.
	if _, err := exec.LookPath("python3"); err != nil {
		t.Skip("python3 unavailable")
	}
}

// runZshPromptSession sources the hook twice between rcBefore and rcAfter,
// feeds input to an interactive zsh on a pty, and returns the output without
// carriage returns or bracketed-paste toggles.
func runZshPromptSession(t *testing.T, rcBefore, rcAfter, input string) string {
	t.Helper()
	directory := t.TempDir()
	reporter, _ := reporterFixture(t, directory)
	script, err := RenderScript(Zsh, reporter)
	if err != nil {
		t.Fatal(err)
	}
	scriptPath := filepath.Join(directory, "ibudo.zsh")
	if err := os.WriteFile(scriptPath, script, 0600); err != nil {
		t.Fatal(err)
	}
	source := "IBUDO_REMOTE_CWD_CHANNEL=private-channel\n. '" + scriptPath + "'\n. '" + scriptPath + "'\n"
	rc := "unsetopt prompt_sp\n" + rcBefore + source + rcAfter
	if err := os.WriteFile(filepath.Join(directory, ".zshrc"), []byte(rc), 0600); err != nil {
		t.Fatal(err)
	}
	command := exec.Command("python3", "-c", ptySpawn, "zsh", "--no-globalrcs", "-i")
	command.Env = []string{"HOME=" + directory, "ZDOTDIR=" + directory, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
	command.Stdin = strings.NewReader(input)
	output, err := command.CombinedOutput()
	if err != nil {
		t.Fatalf("zsh: %v: %q", err, output)
	}
	return strings.NewReplacer("\r", "", "\x1b[?2004h", "", "\x1b[?2004l", "").Replace(string(output))
}

// Nested shells inherit an exported PROMPT_COMMAND but not the hook functions.
func TestBashHookKeepsNestedShellsWorkingWithExportedPromptCommand(t *testing.T) {
	t.Parallel()
	requirePromptMarkBash(t)
	directory := t.TempDir()
	reporter, _ := reporterFixture(t, directory)
	script, err := RenderScript(Bash, reporter)
	if err != nil {
		t.Fatal(err)
	}
	scriptPath := filepath.Join(directory, "ibudo.bash")
	rcfile := filepath.Join(directory, "bashrc")
	if err := os.WriteFile(scriptPath, script, 0600); err != nil {
		t.Fatal(err)
	}
	rc := "export PROMPT_COMMAND='printf \"USER_HOOK %s\\n\" $?'\nIBUDO_REMOTE_CWD_CHANNEL=private-channel\n. '" + scriptPath + "'\n"
	if err := os.WriteFile(rcfile, []byte(rc), 0600); err != nil {
		t.Fatal(err)
	}
	command := exec.Command("bash", "--noprofile", "--rcfile", rcfile, "-i")
	command.Env = []string{"HOME=" + directory, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
	command.Stdin = strings.NewReader("bash --norc -i\necho NESTED\n(exit 3)\nexit\nexit 0\n")
	output, err := command.CombinedOutput()
	if err != nil {
		t.Fatalf("bash: %v: %q", err, output)
	}
	if got := string(output); strings.Contains(got, "not found") || !strings.Contains(got, "NESTED\nUSER_HOOK 0\n") ||
		!strings.Contains(got, "\x1b]133;A;redraw=1\a\x1b]133;C\a") ||
		// The hook's printf replaced $?, but the mark still has the nested shell's status.
		!strings.Contains(got, "USER_HOOK 3\n\x1b]133;D;3\a") {
		t.Fatalf("output=%q", got)
	}
}

// Command timers clear their state in PROMPT_COMMAND and restart it from a DEBUG
// trap, so our commands must not run it in between.
func TestBashHookLeavesDebugTrapsAloneAfterTheUserPromptCommand(t *testing.T) {
	t.Parallel()
	requirePromptMarkBash(t)
	for name, test := range map[string]struct{ hooks, want string }{
		// Only the echo itself.
		"trap set before": {"trap 'count=$((count + 1))' DEBUG\nPROMPT_COMMAND='count=0'", "COUNT=1\n"},
		// The echo, and the one call that follows the user's text.
		"trap set by it": {`PROMPT_COMMAND="count=0; trap 'count=\$((count + 1))' DEBUG"`, "COUNT=2\n"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			directory := t.TempDir()
			reporter, _ := reporterFixture(t, directory)
			script, err := RenderScript(Bash, reporter)
			if err != nil {
				t.Fatal(err)
			}
			scriptPath := filepath.Join(directory, "ibudo.bash")
			rcfile := filepath.Join(directory, "bashrc")
			if err := os.WriteFile(scriptPath, script, 0600); err != nil {
				t.Fatal(err)
			}
			rc := test.hooks + "\nIBUDO_REMOTE_CWD_CHANNEL=private-channel\n. '" + scriptPath + "'\n"
			if err := os.WriteFile(rcfile, []byte(rc), 0600); err != nil {
				t.Fatal(err)
			}
			command := exec.Command("bash", "--noprofile", "--rcfile", rcfile, "-i")
			command.Env = []string{"HOME=" + directory, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
			command.Stdin = strings.NewReader("echo COUNT=$count\nexit 0\n")
			output, err := command.CombinedOutput()
			if err != nil {
				t.Fatalf("bash: %v: %q", err, output)
			}
			if got := string(output); !strings.Contains(got, test.want) {
				t.Fatalf("output=%q", got)
			}
		})
	}
}

// bash-preexec and prompt themes read the command status from later
// PROMPT_COMMAND entries, so ours must hand $? on unchanged.
func TestBashHooksPreserveCommandStatusForLaterPromptCommands(t *testing.T) {
	t.Parallel()
	requirePromptMarkBash(t)
	for name, hooks := range map[string]struct{ before, after string }{
		// In a string, the user's own entry must hand the status on too.
		"string": {`PROMPT_COMMAND='middle=$?; printf "MIDDLE=%s\n" $middle; (exit $middle)'`, `PROMPT_COMMAND+=$'\nprintf "LAST=%s\n" $?'`},
		"array":  {`PROMPT_COMMAND=('printf "MIDDLE=%s\n" $?')`, `PROMPT_COMMAND+=('printf "LAST=%s\n" $?')`},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			directory := t.TempDir()
			reporter, _ := reporterFixture(t, directory)
			script, err := RenderScript(Bash, reporter)
			if err != nil {
				t.Fatal(err)
			}
			scriptPath := filepath.Join(directory, "ibudo.bash")
			rcfile := filepath.Join(directory, "bashrc")
			if err := os.WriteFile(scriptPath, script, 0600); err != nil {
				t.Fatal(err)
			}
			// Under allexport, to prove the captured status is not exported.
			rc := "set -a\n" + hooks.before + "\nexport -n PROMPT_COMMAND\nIBUDO_REMOTE_CWD_CHANNEL=private-channel\n. '" + scriptPath + "'\n" + hooks.after + "\n"
			if err := os.WriteFile(rcfile, []byte(rc), 0600); err != nil {
				t.Fatal(err)
			}
			command := exec.Command("bash", "--noprofile", "--rcfile", rcfile, "-i")
			command.Env = []string{"HOME=" + directory, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
			command.Stdin = strings.NewReader("(exit 3)\ncompgen -e | grep -c ^__ibudo\nexit 0\n")
			output, err := command.CombinedOutput()
			if err != nil {
				t.Fatalf("bash: %v: %q", err, output)
			}
			if got := string(output); !strings.Contains(got, "MIDDLE=3\n\x1b]133;D;3\a\x1b]133;A;redraw=last\aLAST=3\n") ||
				!strings.Contains(got, "\x1b]133;C\a0\nMIDDLE=1\n\x1b]133;D;1\a\x1b]133;A;redraw=last\aLAST=1\n") {
				t.Fatalf("output=%q", got)
			}
		})
	}
}

// The handed-on status must not count as a new failure: errexit would end the
// shell and an ERR trap would fire again for every injected entry.
func TestBashHooksKeepErrexitAndErrTrapQuiet(t *testing.T) {
	t.Parallel()
	requirePromptMarkBash(t)
	for name, hook := range map[string]string{
		"string": `PROMPT_COMMAND+=$'\nprintf "LAST=%s\n" $?'`,
		"array":  `PROMPT_COMMAND+=('printf "LAST=%s\n" $?')`,
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			directory := t.TempDir()
			reporter, _ := reporterFixture(t, directory)
			script, err := RenderScript(Bash, reporter)
			if err != nil {
				t.Fatal(err)
			}
			scriptPath := filepath.Join(directory, "ibudo.bash")
			rcfile := filepath.Join(directory, "bashrc")
			if err := os.WriteFile(scriptPath, script, 0600); err != nil {
				t.Fatal(err)
			}
			rc := "IBUDO_REMOTE_CWD_CHANNEL=private-channel\n. '" + scriptPath + "'\n" + hook + "\nset -eE\ntrap 'echo ERRTRAP' ERR\n"
			if err := os.WriteFile(rcfile, []byte(rc), 0600); err != nil {
				t.Fatal(err)
			}
			command := exec.Command("bash", "--noprofile", "--rcfile", rcfile, "-i")
			command.Env = []string{"HOME=" + directory, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
			// A failure exempt from errexit, so only the prompt entries could end the shell.
			command.Stdin = strings.NewReader("false && true\necho SURVIVED\nexit 0\n")
			output, _ := command.CombinedOutput()
			if got := string(output); strings.Contains(got, "ERRTRAP") || !strings.Contains(got, "LAST=1\n") || !strings.Contains(got, "SURVIVED") {
				t.Fatalf("output=%q", got)
			}
		})
	}
}

// zsh hands every precmd function the command status, so the cwd reporter
// (first) and the marks must not change what later hooks or %? see.
func TestZshHooksPreserveCommandStatusForLaterPrecmdHooks(t *testing.T) {
	t.Parallel()
	requirePromptMarkZsh(t)
	status := "status_precmd() { print -n \"STATUS=$? \"; }\nprecmd_functions+=(status_precmd)\nPROMPT='%?> '\n"
	got := runZshPromptSession(t, status, "", "(exit 3)\nexit 0\n")
	if !strings.Contains(got, "STATUS=3 \x1b]133;D;3\a\x1b]133;A;cl=line;redraw=1\a3> ") {
		t.Fatalf("output=%q", got)
	}
}
