package remotegithub

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"
)

var sessionKeys = strings.Fields("PATH ZDOTDIR GH_CONFIG_DIR XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME XDG_STATE_HOME XDG_RUNTIME_DIR XDG_CONFIG_DIRS XDG_DATA_DIRS SSH_AUTH_SOCK DBUS_SESSION_BUS_ADDRESS LANG LANGUAGE LC_ALL LC_CTYPE LC_COLLATE LC_MESSAGES LC_MONETARY LC_NUMERIC LC_TIME TZ HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY http_proxy https_proxy all_proxy no_proxy SSL_CERT_FILE SSL_CERT_DIR CURL_CA_BUNDLE NODE_EXTRA_CA_CERTS GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN")

func sessionBaseline() map[string]string {
	result := map[string]string{}
	for _, key := range sessionKeys {
		if value, ok := os.LookupEnv(key); ok {
			result[key] = value
		}
	}
	return result
}
func environmentList(values map[string]string) []string {
	result := []string{}
	for k, v := range values {
		result = append(result, k+"="+v)
	}
	return result
}
func copyEnvironment(values map[string]string) map[string]string {
	result := map[string]string{}
	for k, v := range values {
		result[k] = v
	}
	return result
}
func executable(name string, env map[string]string, root string) string {
	for _, dir := range strings.Split(env["PATH"], string(os.PathListSeparator)) {
		if !filepath.IsAbs(dir) {
			dir = filepath.Join(root, dir)
		}
		path := filepath.Join(dir, name)
		if info, err := os.Stat(path); err == nil && !info.IsDir() && info.Mode()&0111 != 0 {
			return path
		}
	}
	return ""
}

// Output and diagnostics never leave this package. A separate stdin pipe keeps
// startup chatter and shell tracing out of the captured environment.
func privateProcess(ctx context.Context, path string, args []string, env map[string]string, dir string, captureStdin bool, limit int64) ([]byte, error) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	cmd := exec.CommandContext(ctx, path, args...)
	cmd.Env = environmentList(env)
	cmd.Dir = dir
	// Interactive shells must not stop on the caller's controlling terminal.
	// A new session also provides the process group used for cancellation.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	cmd.WaitDelay = time.Second
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }
	r, w, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	defer r.Close()
	defer w.Close()
	if captureStdin {
		cmd.Stdin = w
	} else {
		cmd.Stdout = w
	}
	if err = cmd.Start(); err != nil {
		return nil, errors.New("process_failed")
	}
	_ = w.Close()
	defer syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
	type captured struct {
		data []byte
		err  error
	}
	read := make(chan captured, 1)
	go func() {
		data, err := io.ReadAll(io.LimitReader(r, limit+1))
		if int64(len(data)) > limit {
			cancel()
			err = errors.New("too_large")
		}
		read <- captured{data, err}
	}()
	finished := make(chan error, 1)
	go func() { finished <- cmd.Wait() }()
	select {
	case err = <-finished:
	case <-ctx.Done():
		<-finished
		return nil, ctx.Err()
	}
	// Descendants must not retain the capture pipe after the shell exits.
	_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
	select {
	case output := <-read:
		if err != nil || output.err != nil {
			return nil, errors.New("process_failed")
		}
		return output.data, nil
	case <-ctx.Done():
		return nil, ctx.Err()
	case <-time.After(time.Second):
		return nil, errors.New("capture_failed")
	}
}

func resolveEnvironment(ctx context.Context, root string, session map[string]string) (map[string]string, error) {
	account, err := user.Current()
	if err != nil {
		return nil, err
	}
	baseline := copyEnvironment(session)
	baseline["HOME"] = account.HomeDir
	baseline["USER"] = account.Username
	baseline["LOGNAME"] = account.Username
	baseline["TERM"] = "dumb"
	if baseline["PATH"] == "" {
		baseline["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
	}
	var shell string
	if runtime.GOOS == "darwin" {
		data, e := privateProcess(ctx, "/usr/bin/dscl", []string{".", "-read", "/Users/" + account.Username, "UserShell"}, baseline, account.HomeDir, false, 4096)
		if e != nil {
			return nil, e
		}
		_, shell, _ = strings.Cut(strings.TrimSpace(string(data)), ": ")
	} else {
		data, e := privateProcess(ctx, "/usr/bin/getent", []string{"passwd", account.Uid}, baseline, account.HomeDir, false, 16384)
		if e != nil {
			data, e = os.ReadFile("/etc/passwd")
		}
		if e != nil {
			return nil, e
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
		return nil, errors.New("account_shell")
	}
	baseline["SHELL"] = shell
	return captureEnvironment(ctx, root, shell, account.HomeDir, baseline)
}
func captureEnvironment(ctx context.Context, root, shell, home string, baseline map[string]string) (map[string]string, error) {
	quoted := "'" + strings.ReplaceAll(root, "'", "'\\''") + "'"
	var script string
	switch filepath.Base(shell) {
	case "zsh":
		script = "builtin cd -- " + quoted + " || exit 71\nif (( $+functions[precmd] )); then precmd; fi\nfor ibudo_hook in \"${precmd_functions[@]}\"; do \"$ibudo_hook\"; done\nunset ibudo_hook\nexec /usr/bin/env -0 >&0"
	case "bash":
		script = "builtin cd -- " + quoted + " || exit 71\nfor ibudo_hook in \"${PROMPT_COMMAND[@]}\"; do eval \"$ibudo_hook\"; done\nunset ibudo_hook\nexec /usr/bin/env -0 >&0"
	case "fish":
		script = "builtin cd -- " + quoted + "; or exit 71\nemit fish_prompt\nif functions -q fish_prompt; fish_prompt; end\nexec /usr/bin/env -0 >&0"
	default:
		return nil, errors.New("unsupported_shell")
	}
	data, err := privateProcess(ctx, shell, []string{"-l", "-i", "-c", script}, baseline, home, true, 2*1024*1024)
	if err != nil {
		return nil, err
	}
	if len(data) == 0 || data[len(data)-1] != 0 {
		return nil, errors.New("invalid_environment")
	}
	result := map[string]string{}
	for _, entry := range bytes.Split(data[:len(data)-1], []byte{0}) {
		key, value, ok := strings.Cut(string(entry), "=")
		if !ok || key == "" {
			return nil, errors.New("invalid_environment")
		}
		result[key] = value
	}
	return result, nil
}

// LaunchdBaseline excludes inherited repository credentials and refreshes the
// login session inputs before the repository shell is evaluated.
func LaunchdBaseline(ctx context.Context) (map[string]string, error) {
	if runtime.GOOS != "darwin" {
		return nil, errors.New("unsupported_host")
	}
	account, err := user.Current()
	if err != nil {
		return nil, err
	}
	baseline := map[string]string{"HOME": account.HomeDir, "USER": account.Username, "LOGNAME": account.Username, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TERM": "dumb"}
	result := map[string]string{}
	for _, key := range sessionKeys {
		data, err := privateProcess(ctx, "/bin/launchctl", []string{"getenv", key}, baseline, account.HomeDir, false, 128*1024)
		if err != nil {
			return nil, err
		}
		value := strings.TrimSuffix(string(data), "\n")
		if strings.ContainsRune(value, 0) {
			return nil, errors.New("invalid_environment")
		}
		if value != "" {
			result[key] = value
		}
	}
	return result, nil
}
