package remotecwd

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestBashHookReportsInitiallyAndComposesExistingPromptCommand(t *testing.T) {
	t.Parallel()
	if _, err := exec.LookPath("bash"); err != nil {
		t.Skip("bash unavailable")
	}
	directory := t.TempDir()
	reporter, log := reporterFixture(t, directory)
	script, err := RenderScript(Bash, reporter)
	if err != nil {
		t.Fatal(err)
	}
	scriptPath := filepath.Join(directory, "ibudo.bash")
	if err := os.WriteFile(scriptPath, script, 0600); err != nil {
		t.Fatal(err)
	}
	command := exec.Command("bash", "--noprofile", "--norc", "-c", `
set -e
existing() { printf 'existing\n' >> "$1"; }
PROMPT_COMMAND='existing "$1"'
IBUDO_REMOTE_CWD_CHANNEL=private-channel
export IBUDO_REMOTE_CWD_CHANNEL
cd /
. "$3"
[ -z "${IBUDO_REMOTE_CWD_CHANNEL+x}" ]
eval "$PROMPT_COMMAND"
`, "bash", log+".existing", log, scriptPath)
	if output, err := command.CombinedOutput(); err != nil {
		t.Fatalf("bash: %v: %s", err, output)
	}
	data, err := os.ReadFile(log)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Count(string(data), "CALL\n") != 2 || !strings.Contains(string(data), "private-channel\x00bash\x00") {
		t.Fatalf("reports=%q", data)
	}
	if _, err := os.Stat(log + ".existing"); err != nil {
		t.Fatal("existing PROMPT_COMMAND did not run")
	}
}

func TestZshHookReportsInitiallyAndPreservesHookArrayOrder(t *testing.T) {
	t.Parallel()
	if _, err := exec.LookPath("zsh"); err != nil {
		t.Skip("zsh unavailable")
	}
	directory := t.TempDir()
	reporter, log := reporterFixture(t, directory)
	script, err := RenderScript(Zsh, reporter)
	if err != nil {
		t.Fatal(err)
	}
	scriptPath := filepath.Join(directory, "ibudo.zsh")
	if err := os.WriteFile(scriptPath, script, 0600); err != nil {
		t.Fatal(err)
	}
	command := exec.Command("zsh", "-f", "-c", `
set -e
existing() { printf 'existing\n' >> "$1"; }
precmd_functions=(existing)
IBUDO_REMOTE_CWD_CHANNEL=private-channel
export IBUDO_REMOTE_CWD_CHANNEL
cd /
. "$2"
[[ -z ${IBUDO_REMOTE_CWD_CHANNEL+x} ]]
for hook in $precmd_functions; do $hook "$1"; done
`, "zsh", log+".existing", scriptPath)
	if output, err := command.CombinedOutput(); err != nil {
		t.Fatalf("zsh: %v: %s", err, output)
	}
	data, err := os.ReadFile(log)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Count(string(data), "CALL\n") != 2 || !strings.Contains(string(data), "private-channel\x00zsh\x00") {
		t.Fatalf("reports=%q", data)
	}
	if _, err := os.Stat(log + ".existing"); err != nil {
		t.Fatal("existing precmd hook did not run")
	}
}

func TestStartupRetryReportsWithoutAnotherPrompt(t *testing.T) {
	t.Parallel()
	testCases := []struct {
		name       string
		shell      Shell
		executable string
		arguments  []string
	}{
		{
			name:       "bash",
			shell:      Bash,
			executable: "bash",
			arguments:  []string{"--noprofile", "--norc", "-c"},
		},
		{
			name:       "zsh",
			shell:      Zsh,
			executable: "zsh",
			arguments:  []string{"-f", "-c"},
		},
	}
	for _, testCase := range testCases {
		t.Run(testCase.name, func(t *testing.T) {
			t.Parallel()
			if _, err := exec.LookPath(testCase.executable); err != nil {
				t.Skip(testCase.executable + " unavailable")
			}
			directory := t.TempDir()
			reporter, inputs := sequencedReporterFixture(t, directory, []int{2, 2, 2, 0})
			script, err := RenderScript(testCase.shell, reporter)
			if err != nil {
				t.Fatal(err)
			}
			scriptPath := filepath.Join(directory, "ibudo."+testCase.name)
			if err := os.WriteFile(scriptPath, script, 0600); err != nil {
				t.Fatal(err)
			}
			commandText := `
IBUDO_REMOTE_CWD_CHANNEL=private-channel
export IBUDO_REMOTE_CWD_CHANNEL
cd /
. "$1"
attempt=0
while [ ! -f "$2/4" ] && [ "$attempt" -lt 100 ]; do
  sleep 0.02
  attempt=$((attempt + 1))
done
[ -f "$2/4" ]
`
			arguments := append(
				testCase.arguments,
				commandText,
				testCase.executable,
				scriptPath,
				inputs,
			)
			command := exec.Command(testCase.executable, arguments...)
			if output, err := command.CombinedOutput(); err != nil || len(output) != 0 {
				t.Fatalf("%s err=%v output=%q", testCase.name, err, output)
			}
		})
	}
}

func TestBashArrayPromptCommandPreservesOrderAfterReporter(t *testing.T) {
	t.Parallel()
	if _, err := exec.LookPath("bash"); err != nil {
		t.Skip("bash unavailable")
	}
	directory := t.TempDir()
	reporter, log := reporterFixture(t, directory)
	script, err := RenderScript(Bash, reporter)
	if err != nil {
		t.Fatal(err)
	}
	scriptPath := filepath.Join(directory, "ibudo.bash")
	if err := os.WriteFile(scriptPath, script, 0600); err != nil {
		t.Fatal(err)
	}
	command := exec.Command("bash", "--noprofile", "--norc", "-c", `
set -e
first() { printf 'FIRST\n' >> "$1"; }
second() { printf 'SECOND\n' >> "$1"; }
PROMPT_COMMAND=('first "$1"' 'second "$1"')
IBUDO_REMOTE_CWD_CHANNEL=private-channel
export IBUDO_REMOTE_CWD_CHANNEL
. "$2"
: > "$1"
for prompt in "${PROMPT_COMMAND[@]}"; do eval "$prompt"; done
`, "bash", log, scriptPath)
	if output, err := command.CombinedOutput(); err != nil {
		t.Fatalf("bash: %v: %s", err, output)
	}
	data, err := os.ReadFile(log)
	if err != nil {
		t.Fatal(err)
	}
	reportIndex := bytes.Index(data, []byte("CALL\n"))
	firstIndex := bytes.Index(data, []byte("FIRST\n"))
	secondIndex := bytes.Index(data, []byte("SECOND\n"))
	if reportIndex < 0 || firstIndex <= reportIndex || secondIndex <= firstIndex {
		t.Fatalf("order=%q", data)
	}
}

func TestBashPromptSequenceRetriesAndAdvancesAfterInvalidCurrent(t *testing.T) {
	t.Parallel()
	if _, err := exec.LookPath("bash"); err != nil {
		t.Skip("bash unavailable")
	}
	directory := t.TempDir()
	reporter, inputs := sequencedReporterFixture(t, directory, []int{2, 0, 0, 3, 0})
	script, err := RenderScript(Bash, reporter)
	if err != nil {
		t.Fatal(err)
	}
	scriptPath := filepath.Join(directory, "ibudo.bash")
	if err := os.WriteFile(scriptPath, script, 0600); err != nil {
		t.Fatal(err)
	}
	command := exec.Command("bash", "--noprofile", "--norc", "-c", `
set -e
IBUDO_REMOTE_CWD_CHANNEL=private-channel
export IBUDO_REMOTE_CWD_CHANNEL
PWD=/initial
. "$1"
__ibudo_remote_cwd_report
__ibudo_remote_cwd_report
PWD=relative
__ibudo_remote_cwd_report
PWD=/recovered
__ibudo_remote_cwd_report
`, "bash", scriptPath)
	if output, err := command.CombinedOutput(); err != nil || len(output) != 0 {
		t.Fatalf("bash err=%v output=%q", err, output)
	}
	expectedSequences := []string{"0", "0", "0", "1", "2"}
	expectedPaths := []string{"/initial", "/initial", "/initial", "relative", "/recovered"}
	for index := range expectedSequences {
		data, err := os.ReadFile(filepath.Join(inputs, fmt.Sprint(index+1)))
		if err != nil {
			t.Fatal(err)
		}
		fields := strings.Split(string(data[:len(data)-1]), "\x00")
		if len(fields) != 5 || fields[3] != expectedSequences[index] || fields[4] != expectedPaths[index] {
			t.Fatalf("call %d fields=%q", index+1, fields)
		}
	}
}

func TestBashRepeatedGenericFailuresPreserveReporterAndSequence(t *testing.T) {
	t.Parallel()
	if _, err := exec.LookPath("bash"); err != nil {
		t.Skip("bash unavailable")
	}
	directory := t.TempDir()
	reporter, inputs := sequencedReporterFixture(t, directory, []int{0, 0, 2, 2, 2, 0})
	script, err := RenderScript(Bash, reporter)
	if err != nil {
		t.Fatal(err)
	}
	scriptPath := filepath.Join(directory, "ibudo.bash")
	if err := os.WriteFile(scriptPath, script, 0600); err != nil {
		t.Fatal(err)
	}
	command := exec.Command("bash", "--noprofile", "--norc", "-c", `
set -e
IBUDO_REMOTE_CWD_CHANNEL=private-channel
export IBUDO_REMOTE_CWD_CHANNEL
PWD=/initial
. "$1"
PWD=/changed
__ibudo_remote_cwd_report
__ibudo_remote_cwd_report
__ibudo_remote_cwd_report
__ibudo_remote_cwd_report
__ibudo_remote_cwd_report
`, "bash", scriptPath)
	if output, err := command.CombinedOutput(); err != nil || len(output) != 0 {
		t.Fatalf("bash err=%v output=%q", err, output)
	}
	var reporters []string
	var sequences []string
	for index := 1; index <= 6; index++ {
		data, err := os.ReadFile(filepath.Join(inputs, fmt.Sprint(index)))
		if err != nil {
			t.Fatal(err)
		}
		fields := strings.Split(string(data[:len(data)-1]), "\x00")
		reporters = append(reporters, fields[2])
		sequences = append(sequences, fields[3])
	}
	for _, reporterID := range reporters[1:] {
		if reporterID != reporters[0] {
			t.Fatalf("reporters=%q", reporters)
		}
	}
	if !slices.Equal([]string{"0", "1", "1", "1", "1", "1"}, sequences) {
		t.Fatalf("sequences=%q", sequences)
	}
}

func TestReporterReplacementRequiredRotatesAndResendsInTheSamePrompt(t *testing.T) {
	t.Parallel()
	for _, shell := range []struct {
		name Shell
		args []string
	}{
		{Bash, []string{"--noprofile", "--norc"}},
		{Zsh, []string{"-f"}},
	} {
		t.Run(string(shell.name), func(t *testing.T) {
			t.Parallel()
			if _, err := exec.LookPath(string(shell.name)); err != nil {
				t.Skip(shell.name, "unavailable")
			}
			directory := t.TempDir()
			// A helper restart: the first report after it needs a new reporter.
			reporter, inputs := sequencedReporterFixture(t, directory, []int{0, 4, 0})
			script, err := RenderScript(shell.name, reporter)
			if err != nil {
				t.Fatal(err)
			}
			scriptPath := filepath.Join(directory, "ibudo."+string(shell.name))
			if err := os.WriteFile(scriptPath, script, 0600); err != nil {
				t.Fatal(err)
			}
			command := exec.Command(string(shell.name), append(shell.args, "-c", `
IBUDO_REMOTE_CWD_CHANNEL=private-channel
export IBUDO_REMOTE_CWD_CHANNEL
cd /
. "$1"
cd /usr
__ibudo_remote_cwd_report
`, string(shell.name), scriptPath)...)
			if output, err := command.CombinedOutput(); err != nil || len(output) != 0 {
				t.Fatalf("%s err=%v output=%q", shell.name, err, output)
			}
			var reporters, sequences, paths []string
			for index := 1; index <= 3; index++ {
				data, err := os.ReadFile(filepath.Join(inputs, fmt.Sprint(index)))
				if err != nil {
					t.Fatalf("report %d was not sent: %v", index, err)
				}
				fields := strings.Split(string(data[:len(data)-1]), "\x00")
				reporters = append(reporters, fields[2])
				sequences = append(sequences, fields[3])
				paths = append(paths, fields[4])
			}
			if reporters[0] != reporters[1] || reporters[1] == reporters[2] {
				t.Fatalf("reporters=%q", reporters)
			}
			if !slices.Equal([]string{"0", "1", "0"}, sequences) || !slices.Equal([]string{"/", "/usr", "/usr"}, paths) {
				t.Fatalf("sequences=%q paths=%q", sequences, paths)
			}
			if _, err := os.Stat(filepath.Join(inputs, "4")); err == nil {
				t.Fatal("resent more than once")
			}
		})
	}
}

func TestHooksKeepPrivateStateOutOfChildEnvironmentWithAllexport(t *testing.T) {
	t.Parallel()
	for _, shell := range []Shell{Bash, Zsh} {
		t.Run(string(shell), func(t *testing.T) {
			t.Parallel()
			binary, err := exec.LookPath(string(shell))
			if err != nil {
				t.Skipf("%s unavailable", shell)
			}
			directory := t.TempDir()
			reporter, _ := reporterFixture(t, directory)
			rendered, err := RenderScript(shell, reporter)
			if err != nil {
				t.Fatal(err)
			}
			scriptPath := filepath.Join(directory, "ibudo."+string(shell))
			if err := os.WriteFile(scriptPath, rendered, 0600); err != nil {
				t.Fatal(err)
			}
			environmentPath := filepath.Join(directory, "child-environment")
			arguments := []string{"-f", "-c"}
			if shell == Bash {
				arguments = []string{"--noprofile", "--norc", "-c"}
			}
			command := exec.Command(binary, append(arguments, `
set -e
set -a
IBUDO_REMOTE_CWD_CHANNEL=private-channel
PWD=/initial
. "$1"
case $- in *a*) ;; *) exit 91 ;; esac
__ibudo_remote_cwd_report
case $- in *a*) ;; *) exit 92 ;; esac
env > "$2"
`, string(shell), scriptPath, environmentPath)...)
			command.Env = []string{"HOME=" + directory, "PATH=/usr/bin:/bin"}
			if output, err := command.CombinedOutput(); err != nil {
				t.Fatalf("%s: %v: %s", shell, err, output)
			}
			environment, err := os.ReadFile(environmentPath)
			if err != nil {
				t.Fatal(err)
			}
			for _, line := range strings.Split(strings.TrimSpace(string(environment)), "\n") {
				key, _, _ := strings.Cut(line, "=")
				if key == "IBUDO_REMOTE_CWD_CHANNEL" || strings.HasPrefix(key, "__ibudo_remote_cwd_") {
					t.Fatalf("private hook state exported by %s: %q", shell, line)
				}
			}
		})
	}
}

func TestHooksRestoreAllexportWhenReporterIsUnavailable(t *testing.T) {
	t.Parallel()
	for _, shell := range []Shell{Bash, Zsh} {
		for _, reporterState := range []string{"missing", "nonexecutable"} {
			t.Run(string(shell)+"/"+reporterState, func(t *testing.T) {
				t.Parallel()
				binary, err := exec.LookPath(string(shell))
				if err != nil {
					t.Skipf("%s unavailable", shell)
				}
				directory := t.TempDir()
				reporter := filepath.Join(directory, "ibudo-remote-"+strings.Repeat("d", 64))
				if reporterState == "nonexecutable" {
					if err := os.WriteFile(reporter, []byte("#!/bin/sh\n"), 0600); err != nil {
						t.Fatal(err)
					}
				}
				rendered, err := RenderScript(shell, reporter)
				if err != nil {
					t.Fatal(err)
				}
				scriptPath := filepath.Join(directory, "ibudo."+string(shell))
				if err := os.WriteFile(scriptPath, rendered, 0600); err != nil {
					t.Fatal(err)
				}
				environmentPath := filepath.Join(directory, "child-environment")
				arguments := []string{"-f", "-c"}
				if shell == Bash {
					arguments = []string{"--noprofile", "--norc", "-c"}
				}
				command := exec.Command(binary, append(arguments, `
set -e
set -a
IBUDO_REMOTE_CWD_CHANNEL=private-channel
. "$1"
case $- in *a*) ;; *) exit 91 ;; esac
env > "$2"
`, string(shell), scriptPath, environmentPath)...)
				command.Env = []string{"HOME=" + directory, "PATH=/usr/bin:/bin"}
				if output, err := command.CombinedOutput(); err != nil {
					t.Fatalf("%s/%s: %v: %s", shell, reporterState, err, output)
				}
				environment, err := os.ReadFile(environmentPath)
				if err != nil {
					t.Fatal(err)
				}
				for _, line := range strings.Split(strings.TrimSpace(string(environment)), "\n") {
					key, _, _ := strings.Cut(line, "=")
					if key == "IBUDO_REMOTE_CWD_CHANNEL" || strings.HasPrefix(key, "__ibudo_remote_cwd_") {
						t.Fatalf("private hook state exported by %s/%s: %q", shell, reporterState, line)
					}
				}
			})
		}
	}
}

func TestHooksPreservePromptHookExportStatusWithAllexport(t *testing.T) {
	t.Parallel()
	for _, shell := range []Shell{Bash, Zsh} {
		t.Run(string(shell), func(t *testing.T) {
			t.Parallel()
			binary, err := exec.LookPath(string(shell))
			if err != nil {
				t.Skipf("%s unavailable", shell)
			}
			directory := t.TempDir()
			reporter, _ := reporterFixture(t, directory)
			rendered, err := RenderScript(shell, reporter)
			if err != nil {
				t.Fatal(err)
			}
			scriptPath := filepath.Join(directory, "ibudo."+string(shell))
			if err := os.WriteFile(scriptPath, rendered, 0600); err != nil {
				t.Fatal(err)
			}
			environmentPath := filepath.Join(directory, "child-environment")
			arguments := []string{"-f", "-c"}
			setup := "precmd_functions=(); typeset +x precmd_functions"
			assertion := "typeset -p precmd_functions | grep -q '^typeset -ax' && exit 93 || true"
			promptVariable := "precmd_functions="
			if shell == Bash {
				arguments = []string{"--noprofile", "--norc", "-c"}
				setup = "PROMPT_COMMAND=; export -n PROMPT_COMMAND"
				assertion = "declare -p PROMPT_COMMAND | grep -q '^declare -x' && exit 93 || true"
				promptVariable = "PROMPT_COMMAND="
			}
			command := exec.Command(binary, append(arguments, `
set -e
eval "$3"
set -a
IBUDO_REMOTE_CWD_CHANNEL=private-channel
. "$1"
case $- in *a*) ;; *) exit 91 ;; esac
eval "$4"
env > "$2"
`, string(shell), scriptPath, environmentPath, setup, assertion)...)
			command.Env = []string{"HOME=" + directory, "PATH=/usr/bin:/bin"}
			if output, err := command.CombinedOutput(); err != nil {
				t.Fatalf("%s: %v: %s", shell, err, output)
			}
			environment, err := os.ReadFile(environmentPath)
			if err != nil {
				t.Fatal(err)
			}
			if strings.Contains(string(environment), promptVariable) ||
				strings.Contains(string(environment), "__ibudo_remote_cwd_report") {
				t.Fatalf("child inherited broken %s hook: %q", shell, environment)
			}
		})
	}
}

func TestHooksUseNextSequenceWhenReturningToPathAfterInvalidCurrent(t *testing.T) {
	t.Parallel()
	for _, shell := range []Shell{Bash, Zsh} {
		t.Run(string(shell), func(t *testing.T) {
			t.Parallel()
			binary, err := exec.LookPath(string(shell))
			if err != nil {
				t.Skipf("%s unavailable", shell)
			}
			directory := t.TempDir()
			reporter, inputs := sequencedReporterFixture(t, directory, []int{0, 3, 0})
			rendered, err := RenderScript(shell, reporter)
			if err != nil {
				t.Fatal(err)
			}
			scriptPath := filepath.Join(directory, "ibudo."+string(shell))
			if err := os.WriteFile(scriptPath, rendered, 0600); err != nil {
				t.Fatal(err)
			}
			arguments := []string{"-f", "-c"}
			if shell == Bash {
				arguments = []string{"--noprofile", "--norc", "-c"}
			}
			command := exec.Command(binary, append(arguments, `
set -e
IBUDO_REMOTE_CWD_CHANNEL=private-channel
export IBUDO_REMOTE_CWD_CHANNEL
PWD=/same
. "$1"
PWD=relative
__ibudo_remote_cwd_report
PWD=/same
__ibudo_remote_cwd_report
`, string(shell), scriptPath)...)
			if output, err := command.CombinedOutput(); err != nil || len(output) != 0 {
				t.Fatalf("%s err=%v output=%q", shell, err, output)
			}
			var sequences []string
			for index := 1; index <= 3; index++ {
				data, err := os.ReadFile(filepath.Join(inputs, fmt.Sprint(index)))
				if err != nil {
					t.Fatal(err)
				}
				fields := strings.Split(string(data[:len(data)-1]), "\x00")
				sequences = append(sequences, fields[3])
			}
			if !slices.Equal([]string{"0", "1", "2"}, sequences) {
				t.Fatalf("sequences=%q", sequences)
			}
		})
	}
}

func TestReporterLaunchKeepsPrivateFieldsOnStdin(t *testing.T) {
	t.Parallel()
	channel := "secret-sentinel.locator-sentinel"
	reporterID := "reporter-sentinel"
	sequence := "987654321"
	path := "/privacy-path-sentinel"
	for _, shell := range []Shell{Bash, Zsh} {
		t.Run(string(shell), func(t *testing.T) {
			binary, err := exec.LookPath(string(shell))
			if err != nil {
				t.Skipf("%s unavailable", shell)
			}
			directory := t.TempDir()
			reporter, argvLog, envLog, stdinLog := privacyReporterFixture(t, directory)
			rendered, err := RenderScript(shell, reporter)
			if err != nil {
				t.Fatal(err)
			}
			scriptPath := filepath.Join(directory, "ibudo."+string(shell))
			if err := os.WriteFile(scriptPath, rendered, 0600); err != nil {
				t.Fatal(err)
			}
			arguments := []string{"-f", "-c"}
			if shell == Bash {
				arguments = []string{"--noprofile", "--norc", "-c"}
			}
			command := exec.Command(binary, append(arguments, `
set -e
IBUDO_REMOTE_CWD_CHANNEL="$1"
export IBUDO_REMOTE_CWD_CHANNEL
. "$2"
: > "$3"
: > "$4"
: > "$5"
__ibudo_remote_cwd_instance="$6"
__ibudo_remote_cwd_next_sequence="$7"
__ibudo_remote_cwd_receipt_sequence="$7"
__ibudo_remote_cwd_last=/different
PWD="$8"
__ibudo_remote_cwd_report
`, string(shell), channel, scriptPath, argvLog, envLog, stdinLog, reporterID, sequence, path)...)
			var stdout bytes.Buffer
			var stderr bytes.Buffer
			command.Stdout = &stdout
			command.Stderr = &stderr
			if err := command.Run(); err != nil || stdout.Len() != 0 || stderr.Len() != 0 {
				t.Fatalf("%s err=%v stdout=%q stderr=%q", shell, err, stdout.Bytes(), stderr.Bytes())
			}
			argv, err := os.ReadFile(argvLog)
			if err != nil {
				t.Fatal(err)
			}
			if string(argv) != "internal-cwd-report\x00" {
				t.Fatalf("argv=%q", argv)
			}
			environment, err := os.ReadFile(envLog)
			if err != nil {
				t.Fatal(err)
			}
			for _, line := range strings.Split(strings.TrimSpace(string(environment)), "\n") {
				key, _, ok := strings.Cut(line, "=")
				if !ok || (key != "HOME" && key != "PATH" && key != "PWD" && key != "SHLVL" && key != "_") {
					t.Fatalf("unexpected environment=%q", environment)
				}
			}
			privateFields := []string{channel, "secret-sentinel", "locator-sentinel", path, reporterID, sequence}
			exposed := string(argv) + string(environment) + stdout.String() + stderr.String()
			for _, sentinel := range privateFields {
				if strings.Contains(exposed, sentinel) {
					t.Fatalf("%s exposed outside stdin: %q", shell, sentinel)
				}
			}
			stdin, err := os.ReadFile(stdinLog)
			if err != nil {
				t.Fatal(err)
			}
			fields := strings.Split(string(stdin[:len(stdin)-1]), "\x00")
			expected := []string{channel, string(shell), reporterID, sequence, path}
			if fmt.Sprint(fields) != fmt.Sprint(expected) {
				t.Fatalf("stdin fields=%q", fields)
			}
		})
	}
}

func privacyReporterFixture(t *testing.T, directory string) (string, string, string, string) {
	t.Helper()
	argv := filepath.Join(directory, "argv")
	environment := filepath.Join(directory, "environment")
	stdin := filepath.Join(directory, "stdin")
	reporter := filepath.Join(directory, "ibudo-remote-"+strings.Repeat("c", 64))
	script := "#!/bin/sh\n[ \"$1\" = internal-cwd-report ] || exit 1\nprintf '%s\\0' \"$@\" > '" + argv + "'\n/usr/bin/env > '" + environment + "'\ncat > '" + stdin + "'\nprintf 'stdout-sentinel'\nprintf 'stderr-sentinel' >&2\n"
	if err := os.WriteFile(reporter, []byte(script), 0700); err != nil {
		t.Fatal(err)
	}
	return reporter, argv, environment, stdin
}

func reporterFixture(t *testing.T, directory string) (string, string) {
	t.Helper()
	log := filepath.Join(directory, "report.log")
	reporter := filepath.Join(directory, "ibudo-remote-"+strings.Repeat("a", 64))
	script := "#!/bin/sh\n[ \"$#\" -eq 1 ] && [ \"$1\" = internal-cwd-report ] || exit 1\nprintf 'CALL\\n' >> '" + log + "'\ncat >> '" + log + "'\nprintf '\\n' >> '" + log + "'\n"
	if err := os.WriteFile(reporter, []byte(script), 0700); err != nil {
		t.Fatal(err)
	}
	return reporter, log
}

func sequencedReporterFixture(t *testing.T, directory string, statuses []int) (string, string) {
	t.Helper()
	inputs := filepath.Join(directory, "inputs")
	if err := os.Mkdir(inputs, 0700); err != nil {
		t.Fatal(err)
	}
	reporter := filepath.Join(directory, "ibudo-remote-"+strings.Repeat("b", 64))
	statusCases := make([]string, len(statuses))
	for index, status := range statuses {
		statusCases[index] = fmt.Sprintf("%d) exit %d ;;", index+1, status)
	}
	counter := filepath.Join(directory, "count")
	script := "#!/bin/sh\n[ \"$1\" = internal-cwd-report ] || exit 1\ncount=0\n[ ! -f '" + counter + "' ] || count=$(cat '" + counter + "')\ncount=$((count + 1))\nprintf '%s' \"$count\" > '" + counter + "'\ncat > '" + inputs + "/'$count\ncase $count in\n" + strings.Join(statusCases, "\n") + "\n*) exit 1 ;;\nesac\n"
	if err := os.WriteFile(reporter, []byte(script), 0700); err != nil {
		t.Fatal(err)
	}
	return reporter, inputs
}
