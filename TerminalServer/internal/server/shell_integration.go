package server

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// program is the first word of the command, before any shell expansion.
func (c *launchCommand) program() string {
	words := c.Arguments
	if c.Kind == "shell" {
		words = strings.Fields(c.Value)
	}
	if len(words) == 0 {
		return ""
	}
	return words[0]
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

var bashLoginOptions = []string{"-l", "-il", "-li", "--login"}

// addBashShellIntegration makes a login Bash read Ibudo's startup file, which then loads the user's
// own. Bash reads $ENV only in POSIX mode, so --posix is added and the file turns that mode off.
//
// Other options (-c, --norc, --rcfile) and shell expressions keep the user's launch as written.
func (s *server) addBashShellIntegration(env map[string]string, cwd string, r *request, policy *terminalPolicy) {
	words := append([]string{env["SHELL"]}, policy.Arguments...)
	login := true
	if r.Command != nil && r.Command.Kind == "shell" {
		if strings.ContainsAny(r.Command.Value, "'\"\\$`;&|<>()*?[]{}#~!\n") {
			return
		}
		words = strings.Fields(r.Command.Value)
	} else if r.Command != nil {
		words = r.Command.Arguments
		login = slices.ContainsFunc(words, func(word string) bool { return slices.Contains(bashLoginOptions, word) })
	}
	if !login || slices.ContainsFunc(words[1:], func(word string) bool {
		return word != "-i" && !slices.Contains(bashLoginOptions, word)
	}) {
		return
	}
	path, err := executablePath(words[0], env["PATH"], cwd)
	if err != nil || isAppleBash(path) {
		return
	}
	resources := s.ownerResources()
	script := filepath.Join(resources, "shell-integration", "bash", "ibudo.bash")
	if info, err := os.Stat(script); resources == "" || err != nil || info.IsDir() {
		return
	}
	if original, ok := env["ENV"]; ok {
		env["IBUDO_BASH_ENV"] = original
	}
	env["ENV"] = script
	env["IBUDO_BASH_INJECT"] = "1"
	// Bash takes long options only before the single-letter ones.
	words = slices.Insert(slices.Clone(words), 1, "--posix")
	switch {
	case r.Command == nil:
		policy.Arguments = words[1:]
	case r.Command.Kind == "shell":
		r.Command = &launchCommand{Kind: "shell", Value: strings.Join(words, " ")}
	default:
		r.Command = &launchCommand{Kind: "direct", Arguments: words}
	}
}

// isAppleBash reports whether path is macOS's own Bash 3.2, which ignores $ENV in a login shell and
// would stay in POSIX mode.
func isAppleBash(path string) bool {
	info, err := os.Stat(path)
	if err != nil {
		return false
	}
	apple, err := os.Stat("/bin/bash")
	return err == nil && os.SameFile(info, apple)
}
