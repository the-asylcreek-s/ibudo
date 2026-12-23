package sshprofile

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"

	"ibudo-remote/sshclient"
)

func OwnerEnvironment() ([]string, string, error) {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return nil, "", errors.New("missing owner home")
	}
	env := map[string]string{"HOME": home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TERM": "xterm-256color", "SSH_ASKPASS_REQUIRE": "never"}
	for _, key := range []string{"USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "SSH_AUTH_SOCK"} {
		if value, ok := os.LookupEnv(key); ok {
			env[key] = value
		}
	}
	entries := make([]string, 0, len(env))
	for key, value := range env {
		entries = append(entries, key+"="+value)
	}
	sort.Strings(entries)
	return entries, home, nil
}

func SlaveArguments(base []string, socket string, session bool) []string {
	args := []string{"-F", "/dev/null", "-o", "ControlPath=" + socket, "-o", "ControlMaster=no", "-o", "ControlPersist=no", "-o", "ProxyCommand=/usr/bin/false", "-o", "ProxyJump=none", "-o", "PermitLocalCommand=no"}
	if session {
		args = append(args, "-tt", "-o", "ClearAllForwardings=yes")
	}
	for i := 0; i < len(base); {
		switch base[i] {
		case "-i", "-F":
			i += 2
		case "-o", "-l", "-p":
			args = append(args, base[i:i+2]...)
			i += 2
		default:
			args = append(args, base[i:]...)
			return args
		}
	}
	return args
}

func ShellQuote(value string) string { return "'" + strings.ReplaceAll(value, "'", "'\"'\"'") + "'" }
func ShellCommand(executable string, arguments []string) string {
	words := []string{ShellQuote(executable)}
	for _, arg := range arguments {
		words = append(words, ShellQuote(arg))
	}
	return strings.Join(words, " ")
}

// startInFolder makes command start in folder. The login shell that runs it can
// be sh, bash, zsh or fish. A folder that is gone leaves the session in home,
// after cd's own error and this sentence.
func startInFolder(folder, command string) string {
	if folder == "" {
		return command
	}
	// fish treats a backslash as an escape even inside single quotes.
	quoted := strings.ReplaceAll(ShellQuote(folder), `\`, `'\\'`)
	return "cd " + quoted + " || echo " + ShellQuote("That folder no longer exists. If it was a worktree, run git worktree prune.") + "; " + command
}

// helperDigests let the remote launcher wait for the ibudo.session that the
// concurrent helper bootstrap installs instead of running an older one.
func OwnerCommand(profile Profile, locator string, helperDigests []string, startFolder string) (*exec.Cmd, string, error) {
	base, err := Arguments(profile)
	if err != nil {
		return nil, "", err
	}
	env, home, err := OwnerEnvironment()
	if err != nil {
		return nil, "", err
	}
	directory, err := os.MkdirTemp("/tmp", "ibudo-ssh-")
	if err != nil {
		return nil, "", err
	}
	socket := filepath.Join(directory, "s")
	if len(socket) > 86 {
		os.RemoveAll(directory)
		return nil, "", errors.New("SSH socket path too long")
	}
	cmd := OwnerScript("/usr/bin/ssh", base, directory, startInFolder(startFolder, sshclient.SessionCommand(locator, helperDigests...)))
	cmd.Env, cmd.Dir = env, home
	return cmd, directory, nil
}

// The owner and PTY slave share the controlling terminal so ordinary OpenSSH
// host-key/password interaction stays available. Only the server owns this
// script; loss of a viewer cannot run its cleanup trap.
func MasterCheckArguments(socket string) []string {
	return []string{"-F", "/dev/null", "-S", socket, "-O", "check", "ibudo-owned-connection"}
}

func OwnerScript(executable string, base []string, directory string, remoteSession ...string) *exec.Cmd {
	socket := filepath.Join(directory, "s")
	owner := ShellCommand(executable, append([]string{"-M", "-N", "-S", socket, "-o", "ControlPersist=no"}, base...))
	check := ShellCommand(executable, MasterCheckArguments(socket))
	sessionArgs := SlaveArguments(base, socket, true)
	if len(remoteSession) > 0 && remoteSession[0] != "" {
		sessionArgs = append(sessionArgs, remoteSession[0])
	}
	session := ShellCommand(executable, sessionArgs)
	script := fmt.Sprintf(`owner= session= check=
cleanup() {
  trap - EXIT HUP INT TERM
  [ -z "$check" ] || kill -KILL "$check" 2>/dev/null
  [ -z "$session" ] || kill "$session" 2>/dev/null
  [ -z "$owner" ] || kill "$owner" 2>/dev/null
  [ -z "$check" ] || wait "$check" 2>/dev/null
  [ -z "$session" ] || wait "$session" 2>/dev/null
  [ -z "$owner" ] || wait "$owner" 2>/dev/null
  /bin/rm -rf %s
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM
[ -d %s ] || exit 130
%s </dev/tty &
owner=$!
while :; do
  [ -d %s ] || exit 130
  if ! kill -0 "$owner" 2>/dev/null; then
    wait "$owner"
    result=$?
    owner=
    exit "$result"
  fi
  if [ -S %s ]; then
    %s >/dev/null 2>&1 &
    check=$!
    remaining=20
    while kill -0 "$check" 2>/dev/null; do
      if [ "$remaining" -eq 0 ]; then kill -KILL "$check" 2>/dev/null; break; fi
      /bin/sleep 0.05
      remaining=$((remaining - 1))
    done
    wait "$check" 2>/dev/null
    result=$?
    check=
    [ "$result" -ne 0 ] || break
  fi
  /bin/sleep 0.1
done
[ -d %s ] || exit 130
: > %s
%s </dev/tty &
session=$!
wait "$session"
result=$?
session=
exit "$result"
`, ShellQuote(directory), ShellQuote(directory), owner, ShellQuote(directory), ShellQuote(socket), check, ShellQuote(directory), ShellQuote(filepath.Join(directory, "authenticated")), session)
	return exec.Command("/bin/sh", "-c", script)
}
