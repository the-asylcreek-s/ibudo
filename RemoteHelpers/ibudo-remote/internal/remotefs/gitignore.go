package remotefs

import (
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
)

// Matches git's ignore semantics for LocalSearch. The Swift scanner has the same rules in
// IbudoServices/FileSearch/GitIgnoreRules.swift; both are tested against the cases in
// testdata/gitignore/cases.json, which `git ls-files -o --exclude-standard` produced.
//
// Not supported: case-insensitive matching (core.ignorecase), POSIX classes such as
// `[[:alpha:]]`, tracked files (the git index is not read), and a custom core.excludesFile.

// ignoreSet holds the rules of one source (a .gitignore, info/exclude, or the global file).
// Patterns are relative to the directory base components below the repository top.
type ignoreSet struct {
	rules []ignoreRule
	base  int
}

type ignoreRule struct {
	segments []string // "**" stands for any number of directories
	negated  bool
	dirOnly  bool
}

// ignoreStack is the rule sources that apply to one directory, lowest priority first. Only
// entries inside a git work tree have a stack; a nested repository starts a new one. A nil
// stack ignores nothing.
type ignoreStack struct {
	sets []ignoreSet
	dir  []string
}

func parseIgnoreSet(text string, base int) ignoreSet {
	set := ignoreSet{base: base}
	for _, line := range strings.Split(text, "\n") {
		if rule, ok := parseIgnoreRule(strings.TrimSuffix(line, "\r")); ok {
			set.rules = append(set.rules, rule)
		}
	}
	return set
}

func parseIgnoreRule(text string) (ignoreRule, bool) {
	for strings.HasSuffix(text, " ") && !strings.HasSuffix(text, "\\ ") {
		text = text[:len(text)-1]
	}
	if text == "" || strings.HasPrefix(text, "#") {
		return ignoreRule{}, false
	}
	var rule ignoreRule
	if rule.negated = strings.HasPrefix(text, "!"); rule.negated {
		text = text[1:]
	}
	if rule.dirOnly = strings.HasSuffix(text, "/"); rule.dirOnly {
		text = text[:len(text)-1]
	}
	if text == "" {
		return ignoreRule{}, false
	}
	parts := strings.Split(text, "/")
	if len(parts) == 1 {
		parts = []string{"**", parts[0]} // no slash: matches at any depth
	} else if parts[0] == "" {
		parts = parts[1:] // leading slash: anchored to the .gitignore's directory
	}
	rule.segments = parts
	return rule, true
}

// decision is true when ignored, false when re-included by "!", and nil when no rule matches.
// The last matching rule wins.
func (set ignoreSet) decision(path []string, dir bool) *bool {
	path = path[set.base:]
	for i := len(set.rules) - 1; i >= 0; i-- {
		rule := set.rules[i]
		if (dir || !rule.dirOnly) && matchIgnoreSegments(rule.segments, path) {
			ignored := !rule.negated
			return &ignored
		}
	}
	return nil
}

func matchIgnoreSegments(pattern, path []string) bool {
	if len(pattern) == 0 {
		return len(path) == 0
	}
	if pattern[0] == "**" {
		if len(pattern) == 1 {
			return len(path) > 0 // a trailing ** matches what is inside
		}
		for skip := 0; skip <= len(path); skip++ {
			if matchIgnoreSegments(pattern[1:], path[skip:]) {
				return true
			}
		}
		return false
	}
	return len(path) > 0 && globMatch(pattern[0], path[0]) && matchIgnoreSegments(pattern[1:], path[1:])
}

// globMatch is git's wildmatch for one path segment, byte by byte: *, ?, [...] and \ escapes.
func globMatch(pattern, text string) bool {
	for len(pattern) > 0 {
		if pattern[0] == '*' {
			for skip := 0; skip <= len(text); skip++ {
				if globMatch(pattern[1:], text[skip:]) {
					return true
				}
			}
			return false
		}
		if len(text) == 0 {
			return false
		}
		switch {
		case pattern[0] == '?':
			pattern = pattern[1:]
		case pattern[0] == '[':
			matched, rest, ok := matchBracket(pattern, text[0])
			if !ok {
				if text[0] != '[' {
					return false
				}
				pattern = pattern[1:]
			} else if !matched {
				return false
			} else {
				pattern = rest
			}
		default:
			if pattern[0] == '\\' && len(pattern) > 1 {
				pattern = pattern[1:]
			}
			if text[0] != pattern[0] {
				return false
			}
			pattern = pattern[1:]
		}
		text = text[1:]
	}
	return len(text) == 0
}

// matchBracket reports whether b is in the class at the start of pattern, and the pattern after
// its "]". ok is false when the class is unterminated, which makes "[" a literal.
func matchBracket(pattern string, b byte) (matched bool, rest string, ok bool) {
	i := 1
	negated := i < len(pattern) && (pattern[i] == '!' || pattern[i] == '^')
	if negated {
		i++
	}
	for first := true; i < len(pattern); first = false {
		if pattern[i] == ']' && !first {
			return matched != negated, pattern[i+1:], true
		}
		low := pattern[i]
		if low == '\\' && i+1 < len(pattern) {
			i++
			low = pattern[i]
		}
		high := low
		if i+2 < len(pattern) && pattern[i+1] == '-' && pattern[i+2] != ']' {
			high = pattern[i+2]
			i += 2
		}
		if low <= b && b <= high {
			matched = true
		}
		i++
	}
	return false, "", false
}

// globalIgnoreFile is git's default core.excludesFile, or "" when the home directory is unknown.
// A custom core.excludesFile is not read.
func globalIgnoreFile() string {
	configHome := os.Getenv("XDG_CONFIG_HOME")
	if configHome == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return ""
		}
		configHome = filepath.Join(home, ".config")
	}
	return filepath.Join(configHome, "git", "ignore")
}

func globalIgnoreSet() *ignoreSet { return loadIgnoreSet(globalIgnoreFile()) }

// loadIgnoreSet parses the ignore file at path, or returns nil when there is none.
func loadIgnoreSet(path string) *ignoreSet {
	text, ok := readIgnoreFile(path)
	if path == "" || !ok {
		return nil
	}
	set := parseIgnoreSet(text, 0)
	return &set
}

// readIgnoreFile reads a small regular file, never following a final symlink or blocking on a FIFO.
func readIgnoreFile(path string) (string, bool) {
	file, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NONBLOCK|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return "", false
	}
	defer file.Close()
	if info, err := file.Stat(); err != nil || !info.Mode().IsRegular() {
		return "", false
	}
	data, err := io.ReadAll(io.LimitReader(file, 1<<20))
	return string(data), err == nil
}

func pathExists(path string) bool {
	_, err := os.Lstat(path)
	return err == nil
}

// repositoryIgnoreStack holds the rules of the work tree whose top is top: the global excludes,
// then the repository's info/exclude.
func repositoryIgnoreStack(top string, global *ignoreSet) *ignoreStack {
	stack := &ignoreStack{}
	if global != nil {
		stack.sets = append(stack.sets, *global)
	}
	if text, ok := readIgnoreFile(excludeFile(top)); ok {
		stack.sets = append(stack.sets, parseIgnoreSet(text, 0))
	}
	return stack
}

// excludeFile is where git reads info/exclude for the work tree whose top is top: the common git
// directory. A linked worktree or submodule has a .git file naming its git directory, and a linked
// worktree's git directory names the common one in commondir. A .git file that does not parse
// leaves a path below a file, which reads as no excludes.
func excludeFile(top string) string {
	gitDir := filepath.Join(top, ".git")
	if text, ok := readIgnoreFile(gitDir); ok {
		if target, found := strings.CutPrefix(text, "gitdir: "); found {
			gitDir = gitTarget(gitDir, top, target)
		}
	}
	if text, ok := readIgnoreFile(filepath.Join(gitDir, "commondir")); ok {
		gitDir = gitTarget(gitDir, gitDir, text)
	}
	return filepath.Join(gitDir, "info", "exclude")
}

// gitTarget is the path a git pointer file names, relative to base when not absolute, or fallback when
// it names none.
func gitTarget(fallback, base, text string) string {
	switch target := strings.TrimRight(text, "\r\n"); {
	case target == "":
		return fallback
	case filepath.IsAbs(target):
		return target
	default:
		return filepath.Join(base, target)
	}
}

// containingExcludeFile is the exclude file of the work tree directory is in, or "" outside one.
func containingExcludeFile(directory string) string {
	for !pathExists(filepath.Join(directory, ".git")) {
		parent := filepath.Dir(directory)
		if parent == directory {
			return ""
		}
		directory = parent
	}
	return excludeFile(directory)
}

// containingIgnoreStack is the stack for root when it sits inside a work tree, including the
// .gitignore files of the directories above it. It is nil when neither root nor an ancestor
// has a .git. root's own .gitignore is not included; add it with withGitignore.
func containingIgnoreStack(root string, global *ignoreSet) *ignoreStack {
	top := root
	var names []string
	for !pathExists(filepath.Join(top, ".git")) {
		parent := filepath.Dir(top)
		if parent == top {
			return nil
		}
		names = append(names, filepath.Base(top))
		top = parent
	}
	stack := repositoryIgnoreStack(top, global)
	directory := top
	for i := len(names) - 1; i >= 0; i-- {
		stack = stack.withGitignore(directory).entering(names[i])
		directory = filepath.Join(directory, names[i])
	}
	return stack
}

// withGitignore adds the .gitignore in directory, if any.
func (stack *ignoreStack) withGitignore(directory string) *ignoreStack {
	if stack == nil {
		return nil
	}
	text, ok := readIgnoreFile(filepath.Join(directory, ".gitignore"))
	if !ok {
		return stack
	}
	sets := append(stack.sets[:len(stack.sets):len(stack.sets)], parseIgnoreSet(text, len(stack.dir)))
	return &ignoreStack{sets: sets, dir: stack.dir}
}

func (stack *ignoreStack) entering(name string) *ignoreStack {
	if stack == nil {
		return nil
	}
	return &ignoreStack{sets: stack.sets, dir: append(stack.dir[:len(stack.dir):len(stack.dir)], name)}
}

func (stack *ignoreStack) isIgnored(name string, dir bool) bool {
	if stack == nil {
		return false
	}
	path := append(stack.dir[:len(stack.dir):len(stack.dir)], name)
	for i := len(stack.sets) - 1; i >= 0; i-- {
		if decision := stack.sets[i].decision(path, dir); decision != nil {
			return *decision
		}
	}
	return false
}
