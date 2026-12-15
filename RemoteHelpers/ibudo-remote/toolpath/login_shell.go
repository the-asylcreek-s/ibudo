package toolpath

import (
	"bytes"
	"context"
	"errors"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"
)

const (
	captureTimeout = 10 * time.Second
	captureLimit   = 64 * 1024
	// Startup files may print anything; only the text between the markers is the PATH.
	marker = "\x00IBUDO_PATH\x00"
)

// loginShellPath asks the user's login shell for the PATH a new terminal would get.
func loginShellPath(ctx context.Context) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, captureTimeout)
	defer cancel()
	account, err := user.Current()
	if err != nil {
		return "", err
	}
	shell := accountShell(ctx, account)
	var script string
	switch filepath.Base(shell) {
	case "zsh", "bash":
		script = `printf '\0IBUDO_PATH\0%s\0' "$PATH"`
	case "fish":
		script = `printf '\0IBUDO_PATH\0%s\0' (string join : $PATH)`
	default:
		return "", errors.New("toolpath: unsupported shell")
	}
	command := exec.CommandContext(ctx, shell, "-l", "-i", "-c", script)
	// $HOME is the account's home in every real launch; honouring it keeps test helpers, which
	// run with a temporary HOME, off the developer's shell startup files.
	home := os.Getenv("HOME")
	if !filepath.IsAbs(home) {
		home = account.HomeDir
	}
	command.Dir = home
	command.Env = []string{"HOME=" + home, "USER=" + account.Username, "LOGNAME=" + account.Username,
		"SHELL=" + shell, "TERM=dumb", "PATH=" + os.Getenv("PATH")}
	command.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	command.Cancel = func() error { return syscall.Kill(-command.Process.Pid, syscall.SIGKILL) }
	command.WaitDelay = time.Second
	output := &limitedBuffer{limit: captureLimit}
	command.Stdout = output
	if err := command.Run(); err != nil {
		return "", err
	}
	path, ok := parseMarked(output.Bytes())
	if !ok {
		return "", errors.New("toolpath: no PATH in shell output")
	}
	// The process PATH stays as a fallback: a system shell profile may rebuild PATH from scratch.
	return joinPaths(path, os.Getenv("PATH")), nil
}

// joinPaths appends the entries of extra that list does not already hold.
func joinPaths(list, extra string) string {
	seen := map[string]bool{}
	entries := []string{}
	for _, entry := range strings.Split(list+string(os.PathListSeparator)+extra, string(os.PathListSeparator)) {
		if entry != "" && !seen[entry] {
			seen[entry] = true
			entries = append(entries, entry)
		}
	}
	return strings.Join(entries, string(os.PathListSeparator))
}

type limitedBuffer struct {
	bytes.Buffer
	limit int
}

func (b *limitedBuffer) Write(data []byte) (int, error) {
	if room := b.limit - b.Len(); room > 0 {
		b.Buffer.Write(data[:min(room, len(data))])
	}
	return len(data), nil
}

// parseMarked returns the non-empty value between the marker and the next NUL.
func parseMarked(output []byte) (string, bool) {
	_, rest, found := bytes.Cut(output, []byte(marker))
	if !found {
		return "", false
	}
	value, _, terminated := bytes.Cut(rest, []byte{0})
	if !terminated || len(value) == 0 {
		return "", false
	}
	return string(value), true
}

func accountShell(ctx context.Context, account *user.User) string {
	var shell string
	if runtime.GOOS == "darwin" {
		output, _ := exec.CommandContext(ctx, "/usr/bin/dscl", ".", "-read", "/Users/"+account.Username, "UserShell").Output()
		_, shell, _ = strings.Cut(strings.TrimSpace(string(output)), ": ")
	} else {
		data, err := exec.CommandContext(ctx, "getent", "passwd", account.Uid).Output()
		if err != nil {
			data, _ = os.ReadFile("/etc/passwd")
		}
		for _, line := range strings.Split(string(data), "\n") {
			fields := strings.Split(line, ":")
			if len(fields) == 7 && fields[2] == account.Uid {
				shell = fields[6]
				break
			}
		}
	}
	if !filepath.IsAbs(shell) {
		shell = os.Getenv("SHELL")
	}
	return shell
}

// fallbackPath is the process PATH plus, on macOS, what path_helper builds for a login session.
func fallbackPath(ctx context.Context) string {
	path := os.Getenv("PATH")
	if runtime.GOOS != "darwin" {
		return path
	}
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	output, err := exec.CommandContext(ctx, "/usr/libexec/path_helper", "-s").Output()
	if err != nil {
		return path
	}
	// Output looks like: PATH="/usr/local/bin:/usr/bin"; export PATH;
	_, rest, _ := strings.Cut(string(output), `PATH="`)
	helper, _, _ := strings.Cut(rest, `"`)
	if helper == "" {
		return path
	}
	if path == "" {
		return helper
	}
	return path + string(os.PathListSeparator) + helper
}
