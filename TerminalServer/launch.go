package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
)

type launchCommand struct {
	Kind      string   `json:"kind"`
	Value     string   `json:"value,omitempty"`
	Arguments []string `json:"arguments,omitempty"`
}

const serverIDEnvironmentKey = "IBUDO_APP_BOOT_ID"

func (s *server) launch(r request) (*exec.Cmd, error) {
	base := s.command("/bin/zsh", "-f")
	launchEnv := base.Env
	if r.HostDefaults {
		launchEnv = os.Environ()
	}
	env := make(map[string]string)
	for _, entry := range launchEnv {
		key, value, _ := strings.Cut(entry, "=")
		// A server started from an Ibudo shell inherits that pane's control identity.
		if r.HostDefaults && strings.HasPrefix(key, "IBUDO_") {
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
		home, err := os.UserHomeDir()
		if err != nil || !isAbsoluteDirectory(home) {
			return nil, fmt.Errorf("cannot resolve a usable server home directory")
		}
		env["HOME"] = home
		env["TERM"] = "xterm-256color"
		env["COLORTERM"] = "truecolor"
		env["TERM_PROGRAM"] = "ghostty"
		if env["LANG"] == "" && env["LC_ALL"] == "" && env["LC_CTYPE"] == "" {
			env["LANG"] = hostUTF8Locale()
		}
		base.Dir = home
		if isAbsoluteDirectory(r.CWD) {
			base.Dir = r.CWD
		}
		if shell == "" {
			shell = "/bin/zsh"
		}
		if r.Command == nil && filepath.Base(shell) == "zsh" {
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
		switch r.Command.Kind {
		case "shell":
			if strings.TrimSpace(r.Command.Value) == "" || len(r.Command.Arguments) != 0 {
				return nil, fmt.Errorf("invalid shell command")
			}
			args = []string{"/bin/bash", "--noprofile", "--norc", "-c", "exec -l " + r.Command.Value}
		case "direct":
			if len(r.Command.Arguments) == 0 || r.Command.Arguments[0] == "" || r.Command.Value != "" {
				return nil, fmt.Errorf("invalid direct command")
			}
			args = append([]string(nil), r.Command.Arguments...)
		default:
			return nil, fmt.Errorf("unknown command kind %q", r.Command.Kind)
		}
	} else if r.Environment != nil || r.HostDefaults {
		if shell == "" {
			shell = "/bin/sh"
		}
		args = []string{shell}
		login = true
	}
	for _, arg := range args {
		if strings.ContainsRune(arg, 0) {
			return nil, fmt.Errorf("invalid command argument")
		}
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
	resources := s.resourcesRoot
	if resources == "" {
		gui := containingOwnerGUI()
		if gui == "" {
			return
		}
		resources = filepath.Join(gui, "Contents", "Resources")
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
