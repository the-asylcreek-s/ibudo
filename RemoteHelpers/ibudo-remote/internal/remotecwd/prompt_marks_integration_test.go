package remotecwd

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestBashHookMarksPromptAndCommandWhilePreservingUserHooks(t *testing.T) {
	requirePromptMarkBash(t)
	for name, userHook := range map[string]string{
		"string": `PROMPT_COMMAND='printf USER_HOOK; PS1="rebuilt\$ "'`,
		"array":  `PROMPT_COMMAND=('printf USER_HOOK' 'PS1="rebuilt\$ "')`,
	} {
		t.Run(name, func(t *testing.T) {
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
			command.Stdin = strings.NewReader("echo RUN_MARK\nexport -p | grep -E 'PROMPT_COMMAND|PS0' || :\n")
			output, err := command.CombinedOutput()
			if err != nil {
				t.Fatalf("bash: %v: %q", err, output)
			}
			prompt := "USER_HOOK\x1b]133;A\a\x1b]133;P;k=i\arebuilt$ \x1b]133;B\a"
			if got := string(output); !strings.Contains(got, prompt+"echo RUN_MARK\n\x1b]133;C\aRUN_MARK\n"+prompt) ||
				strings.Count(got, "133;A") != 3 || strings.Count(got, "133;P") != 3 || strings.Count(got, "133;C") != 2 ||
				strings.Contains(got, "declare -x") {
				t.Fatalf("output=%q", got)
			}
		})
	}
}

func TestBashHookInstallsUnderNounsetWithoutPromptCommand(t *testing.T) {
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
			command := exec.Command("python3", "-c", "import pty,sys; pty.spawn(sys.argv[1:])", "bash", "--noprofile", "--rcfile", rcfile, "-i")
			command.Env = []string{"HOME=" + directory, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
			command.Stdin = strings.NewReader(input)
			output, err := command.CombinedOutput()
			if err != nil {
				t.Fatalf("bash: %v: %q", err, output)
			}
			got := string(output)
			for _, want := range []string{"PREEXEC<echo one>", "PREEXEC<echo two>", "\x1b]133;A\a\x1b]133;P;k=i\arebuilt$ \x1b]133;B\a", "\x1b]133;C\a"} {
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
	if _, err := exec.LookPath("zsh"); err != nil {
		t.Skip("zsh unavailable")
	}
	if _, err := exec.LookPath("python3"); err != nil {
		t.Skip("python3 unavailable")
	}
	wrapped := "USER_HOOK\x1b]133;A;cl=line;redraw=1\atop\n\x1b]133;P;k=s\arebuilt> \x1b]133;B\a"
	for name, test := range map[string]struct {
		registerFirst bool
		firstPrompt   string
	}{
		// Managed sessions source the hook from .zlogin, after .zshrc registered the theme.
		"registered before": {true, wrapped},
		// A hook registered later is wrapped from the second prompt; zle repairs the first.
		"registered after": {false, "USER_HOOKtop\nrebuilt> \x1b]133;P;k=i\a\x1b]133;B\a"},
	} {
		t.Run(name, func(t *testing.T) {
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
			userHook := "user_precmd() { print -n USER_HOOK; PROMPT=$'top\\nrebuilt> '; }\nprecmd_functions+=(user_precmd)\n"
			// Sourced twice under allexport and nounset to prove the marks are not
			// stacked, exported, or changing the user's options.
			source := "IBUDO_REMOTE_CWD_CHANNEL=private-channel\n. '" + scriptPath + "'\n. '" + scriptPath + "'\n"
			rc := "unsetopt prompt_sp\nset -a -u\n" + source + userHook
			if test.registerFirst {
				rc = "unsetopt prompt_sp\nset -a -u\n" + userHook + source
			}
			if err := os.WriteFile(filepath.Join(directory, ".zshrc"), []byte(rc), 0600); err != nil {
				t.Fatal(err)
			}
			command := exec.Command("python3", "-c", "import pty,sys; pty.spawn(sys.argv[1:])", "zsh", "--no-globalrcs", "-i")
			command.Env = []string{"HOME=" + directory, "ZDOTDIR=" + directory, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
			command.Stdin = strings.NewReader("echo RUN_MARK\ntypeset +x | grep -c __ibudo_prompt\n[[ -o allexport && -o nounset ]] && echo OPTIONS_KEPT\nexit\n")
			output, err := command.CombinedOutput()
			if err != nil {
				t.Fatalf("zsh: %v: %q", err, output)
			}
			got := strings.NewReplacer("\r", "", "\x1b[?2004h", "", "\x1b[?2004l", "").Replace(string(output))
			if !strings.Contains(got, test.firstPrompt+"echo RUN_MARK\n\x1b]133;C\aRUN_MARK\n"+wrapped) ||
				strings.Count(got, "133;B") != 4 || strings.Count(got, "133;C") != 4 ||
				!strings.Contains(got, "\x1b]133;C\a0\n") || !strings.Contains(got, "OPTIONS_KEPT") {
				t.Fatalf("output=%q", got)
			}
		})
	}
}

// Nested shells inherit an exported PROMPT_COMMAND but not the hook functions.
func TestBashHookKeepsNestedShellsWorkingWithExportedPromptCommand(t *testing.T) {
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
	rc := "export PROMPT_COMMAND='printf \"USER_HOOK\\n\"'\nIBUDO_REMOTE_CWD_CHANNEL=private-channel\n. '" + scriptPath + "'\n"
	if err := os.WriteFile(rcfile, []byte(rc), 0600); err != nil {
		t.Fatal(err)
	}
	command := exec.Command("bash", "--noprofile", "--rcfile", rcfile, "-i")
	command.Env = []string{"HOME=" + directory, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
	command.Stdin = strings.NewReader("bash --norc -i\necho NESTED\nexit\n")
	output, err := command.CombinedOutput()
	if err != nil {
		t.Fatalf("bash: %v: %q", err, output)
	}
	if got := string(output); strings.Contains(got, "not found") || !strings.Contains(got, "NESTED\nUSER_HOOK\n") {
		t.Fatalf("output=%q", got)
	}
}
