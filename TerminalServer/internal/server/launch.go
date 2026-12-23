package server

import (
	"fmt"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"syscall"

	"ibudo-remote/fishshell"
)

type launchCommand struct {
	Kind      string   `json:"kind"`
	Value     string   `json:"value,omitempty"`
	Arguments []string `json:"arguments,omitempty"`
}

func (c launchCommand) argv() ([]string, error) {
	switch c.Kind {
	case "shell":
		if strings.TrimSpace(c.Value) == "" || len(c.Arguments) != 0 || strings.ContainsRune(c.Value, 0) {
			return nil, fmt.Errorf("invalid shell command")
		}
		return []string{"/bin/bash", "--noprofile", "--norc", "-c", "exec -l " + c.Value}, nil
	case "direct":
		if len(c.Arguments) == 0 || c.Arguments[0] == "" || c.Value != "" {
			return nil, fmt.Errorf("invalid direct command")
		}
		for _, arg := range c.Arguments {
			if strings.ContainsRune(arg, 0) {
				return nil, fmt.Errorf("invalid command argument")
			}
		}
		return append([]string(nil), c.Arguments...), nil
	default:
		return nil, fmt.Errorf("unknown command kind %q", c.Kind)
	}
}

const serverIDEnvironmentKey = "IBUDO_APP_BOOT_ID"

func (s *server) prepareTerminalLaunch(r *request) (*exec.Cmd, error) {
	var policy terminalPolicy
	// Older forwarded viewers sent their own scrollback settings with hostDefaults.
	if r.HostDefaults || (r.ScrollbackLimit == nil && r.ScrollbackLimitLines == nil) {
		if s.host != nil {
			resolved, err := loadTerminalPolicy(s.host.terminalPolicyPath)
			if err != nil && r.HostDefaults {
				return nil, err
			}
			policy = resolved
		}
		r.ScrollbackLimit = policy.ScrollbackLimit
		r.ScrollbackLimitLines = policy.ScrollbackLimitLines
	}
	return s.launch(*r, policy)
}

func (s *server) launch(r request, policy terminalPolicy) (*exec.Cmd, error) {
	base := s.command("/bin/zsh", "-f")
	launchEnv := base.Env
	if r.HostDefaults {
		launchEnv = os.Environ()
	}
	env := make(map[string]string)
	for _, entry := range launchEnv {
		key, value, _ := strings.Cut(entry, "=")
		// A server started from an Ibudo shell inherits that pane's control identity.
		if r.HostDefaults && (strings.HasPrefix(key, "IBUDO_") || key == "TMUX" || key == "TMUX_PANE") {
			continue
		}
		env[key] = value
	}
	if r.Environment != nil {
		env = r.Environment
		base.Dir = env["HOME"]
	}
	shell := env["SHELL"]
	if r.HostDefaults {
		home, err := s.userHomeDir()
		if err != nil || !isAbsoluteDirectory(home) {
			return nil, fmt.Errorf("cannot resolve a usable server home directory")
		}
		maps.Copy(env, s.hostEnv)
		env["HOME"] = home
		env["TERM"] = "xterm-256color"
		env["COLORTERM"] = "truecolor"
		env["TERM_PROGRAM"] = "ghostty"
		if policy.Locale != "" {
			for key := range env {
				if strings.HasPrefix(key, "LC_") {
					delete(env, key)
				}
			}
			env["LANG"] = policy.Locale
		}
		if !r.Recreate {
			maps.Copy(env, r.EnvironmentOverrides)
		}
		maps.Copy(env, policy.Environment)
		if pane := r.PaneIdentity; pane != nil {
			delete(env, "IBUDO_SOCKET_PATH")
			if route, err := os.Stat(policy.ControlSocketPath); err == nil && route.Mode()&os.ModeSocket != 0 {
				env["IBUDO_SOCKET_PATH"] = policy.ControlSocketPath
			}
			env[serverIDEnvironmentKey] = s.id
			env["IBUDO_WORKSPACE_ID"] = pane.WorkspaceID
			env["IBUDO_WORKSPACE_TAB_ID"] = pane.WorkspaceTabID
			env["IBUDO_PANE_ID"] = pane.PaneID
			env["IBUDO_PANE_INDEX"] = strconv.Itoa(pane.PaneIndex)
		}
		if env["LANG"] == "" && env["LC_ALL"] == "" && env["LC_CTYPE"] == "" {
			env["LANG"] = hostUTF8Locale()
		}
		base.Dir = home
		const readAndSearch = 4 | 1
		if isAbsoluteDirectory(r.CWD) && syscall.Access(r.CWD, readAndSearch) == nil {
			base.Dir = r.CWD
		}
		if policy.Shell != "" {
			env["SHELL"] = policy.Shell
		}
		shell = env["SHELL"]
		if shell == "" {
			shell = "/bin/zsh"
		}
		// The app publishes the account shell as the command when none is configured.
		defaultFish := filepath.Base(shell) == "fish" && policy.Command != nil &&
			policy.Command.Kind == "shell" && policy.Command.Value == shell
		if policy.Command != nil && !defaultFish {
			r.Command = policy.Command
		}
		if (r.Command == nil || policy.ShellIntegration != nil) &&
			(policy.ShellIntegration == nil || *policy.ShellIntegration) && filepath.Base(shell) == "zsh" {
			s.addZshShellIntegration(env)
		}
	} else if r.CWD != "" {
		base.Dir = r.CWD
	}
	// Local-control requests from a shell must name the server that started it: unlike the app,
	// that server outlives every launch the shell is attached to.
	if _, ok := env[serverIDEnvironmentKey]; ok {
		env[serverIDEnvironmentKey] = s.id
	}
	env["IBUDO_NAMESPACE"] = s.namespace
	entries := make([]string, 0, len(env))
	for key, value := range env {
		if key == "" || strings.ContainsAny(key, "=\x00") || strings.ContainsRune(value, 0) {
			return nil, fmt.Errorf("invalid environment")
		}
		entries = append(entries, key+"="+value)
	}
	sort.Strings(entries)
	args := []string{"/bin/zsh", "-f"}
	login := false
	if r.Command != nil {
		var err error
		args, err = r.Command.argv()
		if err != nil {
			return nil, err
		}
	} else if r.Environment != nil || r.HostDefaults {
		if shell == "" {
			shell = "/bin/sh"
		}
		args = []string{shell}
		if r.HostDefaults {
			if (policy.ShellIntegration == nil || *policy.ShellIntegration) && filepath.Base(shell) == "fish" {
				args = append(args, "-C", fishshell.Init)
			}
			args = append(args, policy.Arguments...)
		}
		login = true
	}

	if strings.ContainsRune(args[0], 0) {
		return nil, fmt.Errorf("invalid command argument")
	}
	path, err := executablePath(args[0], env["PATH"], base.Dir)
	if err != nil {
		return nil, err
	}
	// Resolve explicitly before exec.Command: Go otherwise searches the server PATH.
	cmd := exec.Command(path, args[1:]...)
	cmd.Args = args
	if login {
		cmd.Args[0] = "-" + filepath.Base(args[0])
	}
	cmd.Env = entries
	cmd.Dir = base.Dir
	return cmd, nil
}

func (s *server) addZshShellIntegration(env map[string]string) {
	resources := s.ownerResources()
	if resources == "" {
		return
	}
	zdotdir := filepath.Join(resources, "shell-integration", "zsh")
	if info, err := os.Stat(filepath.Join(zdotdir, ".zshenv")); err != nil || info.IsDir() {
		return
	}
	env["GHOSTTY_RESOURCES_DIR"] = resources
	if original := env["ZDOTDIR"]; original != "" && original != zdotdir {
		env["GHOSTTY_ZSH_ZDOTDIR"] = original
	}
	env["ZDOTDIR"] = zdotdir
}

func isAbsoluteDirectory(path string) bool {
	if !filepath.IsAbs(path) {
		return false
	}
	info, err := os.Stat(path)
	return err == nil && info.IsDir()
}

func executablePath(name, path, cwd string) (string, error) {
	if strings.ContainsRune(name, '/') {
		return name, nil
	}
	for _, dir := range filepath.SplitList(path) {
		if !filepath.IsAbs(dir) {
			dir = filepath.Join(cwd, dir)
		}
		candidate := filepath.Join(dir, name)
		info, err := os.Stat(candidate)
		if err == nil && !info.IsDir() && info.Mode()&0111 != 0 {
			return filepath.Abs(candidate)
		}
	}
	return "", fmt.Errorf("command %q not found in requested PATH", name)
}
