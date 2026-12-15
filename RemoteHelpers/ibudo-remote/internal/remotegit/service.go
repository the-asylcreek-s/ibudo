package remotegit

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"

	"ibudo-remote/toolpath"
)

const MaximumBindings = 4096

type Service struct {
	conflictAfterReplace func() // Test seam for external saves between publication and recapture.
	Executable           string
	RestrictReadCommands bool
	// Tools finds git on the user's PATH; nil means toolpath.Default.
	Tools *toolpath.Resolver
	// NetworkEnvironment supplies the owner's repository shell environment for
	// fetch, pull, push and ls-remote when the request has no snapshot.
	NetworkEnvironment func(ctx context.Context, root string) (map[string]string, error)
	devLink            string   // Test seam: the xcode-select link; empty means the system's.
	developerDirs      []string // Test seam: Xcode locations tried last; nil means the system's.
	mu                 sync.Mutex
	repositories       map[string]string
	conflictRoots      map[string]string
}

func New() *Service {
	return &Service{Executable: "git", repositories: map[string]string{}, conflictRoots: map[string]string{}}
}

func (service *Service) Execute(ctx context.Context, request Request, input *os.File, emit func(Event) error) Result {
	if request.Method == "git.discover" {
		return service.discover(ctx, request.CWD)
	}
	root := request.Root
	if !service.ValidateBinding(request.Repository, root) {
		return Result{ExitCode: 126, Code: "invalid_repository"}
	}
	if request.Method == "git.conflictRead" || request.Method == "git.replace" || request.Method == "git.conflictStage" {
		owned, identity, err := conflictDirectory(root)
		if err != nil {
			return conflictFailure(err)
		}
		defer owned.Close()
		service.mu.Lock()
		expectedIdentity := service.conflictRoots[request.Repository]
		service.mu.Unlock()
		if identity != expectedIdentity {
			return conflictFailure(conflictError("stale"))
		}
		return service.conflict(ctx, root, request, input, emit)
	}
	if request.Method == "git.read" || request.Method == "git.stat" || request.Method == "git.markerStat" || request.Method == "git.markersStat" {
		return service.file(ctx, root, request)
	}
	if request.Method != "git.run" || !validArguments(request.Arguments) || !validEnvironment(request.Environment) || request.TimeoutMS < 1 || request.TimeoutMS > 3600000 {
		return Result{ExitCode: 126, Code: "invalid_request"}
	}
	return service.run(ctx, root, request, input, emit)
}

func (service *Service) discover(ctx context.Context, cwd string) Result {
	if !filepath.IsAbs(cwd) || strings.ContainsRune(cwd, 0) {
		return Result{ExitCode: 126, Code: "invalid_path"}
	}
	cwd, err := filepath.EvalSymlinks(cwd)
	if err != nil {
		return Result{ExitCode: 1, Code: "invalid_path"}
	}
	roots := []string{}
	if root, code := service.resolve(ctx, cwd); code == "" {
		roots = append(roots, root)
	} else if code == "missing_git" {
		return Result{ExitCode: 127, Code: code}
	} else {
		children, err := os.ReadDir(cwd)
		if err != nil {
			return Result{ExitCode: 1, Code: "invalid_path"}
		}
		if len(children) > MaximumBindings {
			return Result{ExitCode: 1, Code: "too_large"}
		}
		for _, child := range children {
			if ctx.Err() != nil {
				return Result{ExitCode: 1, Cancelled: true}
			}
			path := filepath.Join(cwd, child.Name())
			info, err := os.Stat(path)
			if err != nil || !info.IsDir() {
				continue
			}
			// A repository's top level always has a .git entry (a directory, or a file for worktrees and
			// submodules); skipping the rest keeps a large non-repository folder from spawning git per child.
			if _, err := os.Lstat(filepath.Join(path, ".git")); err != nil {
				continue
			}
			canonical, err := filepath.EvalSymlinks(path)
			if err != nil {
				continue
			}
			root, code := service.resolve(ctx, path)
			if code == "" && root == canonical {
				roots = append(roots, root)
			}
		}
	}
	sort.Slice(roots, func(i, j int) bool {
		a, b := strings.ToLower(filepath.Base(roots[i])), strings.ToLower(filepath.Base(roots[j]))
		if a == b {
			return roots[i] < roots[j]
		}
		return a < b
	})
	result := Result{Repositories: []Repository{}}
	seen := map[string]bool{}
	service.mu.Lock()
	defer service.mu.Unlock()
	for _, root := range roots {
		if seen[root] {
			continue
		}
		seen[root] = true
		existingToken := ""
		for token, existingRoot := range service.repositories {
			if existingRoot == root {
				existingToken = token
				break
			}
		}
		if existingToken != "" {
			result.Repositories = append(result.Repositories, Repository{Root: root, Token: existingToken})
			continue
		}
		if len(service.repositories) >= MaximumBindings {
			return Result{ExitCode: 1, Code: "too_large"}
		}
		var tokenBytes [16]byte
		if _, err := rand.Read(tokenBytes[:]); err != nil {
			return Result{ExitCode: 1, Code: "internal_error"}
		}
		token := hex.EncodeToString(tokenBytes[:])
		service.repositories[token] = root
		if owned, identity, err := conflictDirectory(root); err == nil {
			service.conflictRoots[token] = identity
			owned.Close()
		}
		result.Repositories = append(result.Repositories, Repository{Root: root, Token: token})
	}
	return result
}

func (service *Service) resolve(ctx context.Context, path string) (string, string) {
	var output []byte
	result := service.run(ctx, path, Request{Arguments: []string{"rev-parse", "--path-format=absolute", "--show-toplevel"}, TimeoutMS: 5000, StdoutLimit: 16384, StderrLimit: 0}, nil, func(event Event) error {
		if event.Kind == "stdout" {
			output = append(output, event.Data...)
		}
		return nil
	})
	if result.Code != "" {
		return "", result.Code
	}
	if result.ExitCode != 0 || result.StdoutTruncated {
		return "", "not_repository"
	}
	root := strings.TrimSuffix(string(output), "\n")
	if !filepath.IsAbs(root) {
		return "", "not_repository"
	}
	canonical, err := filepath.EvalSymlinks(root)
	if err != nil {
		return "", "invalid_path"
	}
	return canonical, ""
}

func validArguments(arguments []string) bool {
	if len(arguments) == 0 || len(arguments) > 4096 {
		return false
	}
	commandIndex := 0
	if arguments[0] == "--literal-pathspecs" {
		commandIndex++
	}
	if commandIndex == len(arguments) {
		return false
	}
	if arguments[commandIndex] == "config" {
		return len(arguments) == commandIndex+3 && arguments[commandIndex+1] == "--get" && strings.HasPrefix(arguments[commandIndex+2], "remote.") && strings.HasSuffix(arguments[commandIndex+2], ".gh-resolved")
	}
	switch arguments[commandIndex] {
	case "checkout":
		if !validCheckoutArguments(arguments[commandIndex:]) {
			return false
		}
	case "ls-files", "check-attr", "rev-parse", "status", "for-each-ref", "remote", "symbolic-ref", "rev-list", "log", "diff", "cat-file", "show-ref", "check-ref-format", "merge-base", "branch", "switch", "add", "reset", "restore", "clean", "commit", "stash", "apply", "hash-object", "commit-tree", "update-ref", "fetch", "pull", "push", "merge", "ls-remote":
	default:
		return false
	}
	options := true
	for _, argument := range arguments {
		if strings.ContainsRune(argument, 0) || len(argument) > 65536 {
			return false
		}
		options = options && argument != "--"
		// Git accepts any unambiguous abbreviation of a long option.
		name, _, _ := strings.Cut(argument, "=")
		abbreviated := options && len(name) > 2 && strings.HasPrefix(name, "--")
		for _, prefix := range []string{"--exec", "--upload-pack", "--receive-pack", "--ext-diff", "--output", "--git-dir", "--work-tree", "--config-env", "--exec-path"} {
			if strings.HasPrefix(argument, prefix) || abbreviated && strings.HasPrefix(prefix, name) {
				return false
			}
		}
	}
	return true
}

func validEnvironment(environment map[string]string) bool {
	for key, value := range environment {
		if strings.ContainsRune(value, 0) || len(value) > 256 {
			return false
		}
		switch key {
		case "GIT_NO_LAZY_FETCH", "GIT_TERMINAL_PROMPT", "LC_ALL":
		default:
			return false
		}
	}
	return true
}

// ValidateBinding is shared by Git and GitHub contexts on the authenticated channel.
func (service *Service) ValidateBinding(token, root string) bool {
	service.mu.Lock()
	bound, valid := service.repositories[token]
	service.mu.Unlock()
	canonical, err := filepath.EvalSymlinks(root)
	return valid && bound == root && err == nil && canonical == root
}

// ValidateCheckoutBinding also checks that Git still recognizes the bound root.
func (service *Service) ValidateCheckoutBinding(ctx context.Context, token, root string) bool {
	if !service.ValidateBinding(token, root) {
		return false
	}
	resolved, code := service.resolve(ctx, root)
	return code == "" && resolved == root
}

func validCheckoutArguments(arguments []string) bool {
	safeName := func(value string) bool { return value != "" && !strings.HasPrefix(value, "-") }
	if len(arguments) == 3 {
		return safeName(arguments[1]) && arguments[2] == "--"
	}
	if len(arguments) == 5 && arguments[1] == "-b" && safeName(arguments[2]) && arguments[4] == "--" {
		oid := arguments[3]
		if len(oid) != 40 && len(oid) != 64 {
			return false
		}
		for _, c := range oid {
			if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
				return false
			}
		}
		return true
	}
	return len(arguments) == 6 && arguments[1] == "--track" && arguments[2] == "-b" && safeName(arguments[3]) && strings.HasPrefix(arguments[4], "refs/remotes/") && arguments[5] == "--"
}

func (service *Service) forgetGit() {
	if service.Executable == "git" {
		service.tools().Invalidate("git")
	}
}
