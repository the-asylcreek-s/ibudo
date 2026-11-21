package remotegit

import (
	"bytes"
	"context"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

const readSandbox = "(version 1) (allow default) (deny process-fork)"

// The /usr/bin/git launcher may fork xcodebuild to locate the selected tool.
var toolchainGit = sync.OnceValue(func() string {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	selectDeveloperDir := exec.CommandContext(ctx, "/usr/bin/xcode-select", "-p")
	selectDeveloperDir.Dir = "/"
	output, err := selectDeveloperDir.Output()
	directory := strings.TrimRight(string(output), "\r\n")
	if err == nil && filepath.IsAbs(directory) {
		git := filepath.Join(directory, "usr/bin/git")
		if path, err := exec.LookPath(git); err == nil {
			return path
		}
	}
	return "/usr/bin/git"
})

// launcherGit resolves /usr/bin/git the way the launcher would for this environment.
func launcherGit(env []string) string {
	for i := len(env) - 1; i >= 0; i-- {
		if value, ok := strings.CutPrefix(env[i], "DEVELOPER_DIR="); ok {
			if git := developerDirGit(value); git != "" {
				return git
			}
			break
		}
	}
	return toolchainGit()
}

func developerDirGit(directory string) string {
	if !filepath.IsAbs(directory) {
		return ""
	}
	for _, candidate := range []string{"usr/bin/git", "Contents/Developer/usr/bin/git"} {
		if path, err := exec.LookPath(filepath.Join(directory, candidate)); err == nil {
			return path
		}
	}
	return ""
}

func readsWithoutTransport(args []string) bool {
	if len(args) > 0 && args[0] == "--literal-pathspecs" {
		args = args[1:]
	}
	if len(args) == 0 {
		return false
	}
	switch args[0] {
	case "cat-file", "check-attr", "check-ref-format", "diff", "for-each-ref",
		"log", "ls-files", "ls-tree", "merge-base", "rev-list", "rev-parse", "show", "show-ref", "status":
		return true
	case "config":
		return len(args) == 3 && args[1] == "--get" && !strings.HasPrefix(args[2], "-")
	case "hash-object":
		return slices.Equal(args, []string{"hash-object", "-t", "tree", "/dev/null"}) ||
			len(args) >= 4 && args[1] == "--no-filters" && args[2] == "--"
	case "ls-remote":
		return len(args) >= 3 && args[1] == "--get-url" && hasSingleOperand(args)
	case "remote":
		return len(args) == 1 || len(args) == 2 && args[1] == "-v" ||
			len(args) >= 3 && args[1] == "get-url" && hasSingleOperand(args)
	case "stash":
		return len(args) > 1 && (args[1] == "list" || args[1] == "show")
	case "symbolic-ref":
		if len(args) < 2 || strings.HasPrefix(args[len(args)-1], "-") {
			return false
		}
		for _, arg := range args[1 : len(args)-1] {
			if arg != "--quiet" && arg != "-q" && arg != "--short" {
				return false
			}
		}
		return true
	}
	return false
}

func hasSingleOperand(args []string) bool {
	return len(args) == 3 && args[2] != "" && !strings.HasPrefix(args[2], "-") ||
		len(args) == 4 && args[2] == "--" && args[3] != ""
}

func restrictedRead(ctx context.Context, git string, base, args, env []string) ([]string, []string) {
	base = append([]string{"-p", readSandbox, git}, base...)
	base = append(base, "--no-pager", "-c", "log.showSignature=false", "-c", "core.hooksPath=/dev/null",
		"-c", "status.submoduleSummary=false", "-c", "diff.submodule=short")
	env = append(env, "GIT_NO_LAZY_FETCH=1")
	if args[0] == "--literal-pathspecs" {
		base = append(base, args[0])
		args = args[1:]
	}
	switch args[0] {
	case "status", "diff":
		env = withoutFilters(ctx, base, env)
		args = slices.Insert(slices.Clone(args), 1, "--ignore-submodules=dirty")
	case "stash":
		if args[1] == "list" {
			// Git's stash list forks. Match only refs/stash, including when absent.
			args = append(append([]string{"log", "-g", "--first-parent"}, args[2:]...), "--glob=refs/stas[h]", "--")
		} else {
			args = slices.Insert(slices.Clone(args), 2, "--no-ext-diff", "--no-textconv")
		}
	}
	switch args[0] {
	case "diff", "log", "show":
		args = slices.Insert(slices.Clone(args), 1, "--no-ext-diff", "--no-textconv")
	}
	return append(base, args...), env
}

func withoutFilters(ctx context.Context, base, env []string) []string {
	var names bytes.Buffer
	stdout := boundedOutput{limit: 65536, kind: "stdout", emit: func(event Event) error {
		_, err := names.Write(event.Data)
		return err
	}}
	args := append(slices.Clone(base), "config", "--null", "--name-only", "--get-regexp", `^filter\..*\.(clean|smudge|process|required)$`)
	probe := exec.CommandContext(ctx, "/usr/bin/sandbox-exec", args...)
	probe.Env, probe.Stdout = env, &stdout
	if probe.Run() != nil || stdout.truncated {
		return env
	}
	count := 0
	for _, pair := range env {
		if value, ok := strings.CutPrefix(pair, "GIT_CONFIG_COUNT="); ok && value != "" {
			var err error
			count, err = strconv.Atoi(value)
			if err != nil || count < 0 || count > 1<<24 {
				return env
			}
		}
	}
	seen := map[string]bool{}
	for name := range strings.SplitSeq(names.String(), "\x00") {
		end := strings.LastIndexByte(name, '.')
		if end < len("filter.") || seen[name[:end]] {
			continue
		}
		driver := name[:end]
		seen[driver] = true
		for _, setting := range []string{"clean=", "smudge=", "process=", "required=false"} {
			key, value, _ := strings.Cut(setting, "=")
			index := strconv.Itoa(count)
			env = append(env, "GIT_CONFIG_KEY_"+index+"="+driver+"."+key, "GIT_CONFIG_VALUE_"+index+"="+value)
			count++
		}
	}
	return append(env, "GIT_CONFIG_COUNT="+strconv.Itoa(count))
}
