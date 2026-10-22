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
)

type Service struct {
	conflictAfterReplace func() // Test seam for external saves between publication and recapture.
	Executable           string
	mu                   sync.Mutex
	repositories         map[string]string
	conflictRoots        map[string]string
}

func New() *Service {
	return &Service{Executable: "git", repositories: map[string]string{}, conflictRoots: map[string]string{}}
}

func (service *Service) Execute(ctx context.Context, request Request, input *os.File, emit func(Event) error) Result {
	if request.Method == "git.discover" {
		return service.discover(ctx, request.CWD)
	}
	service.mu.Lock()
	root, valid := service.repositories[request.Repository]
	service.mu.Unlock()
	canonical, rootError := filepath.EvalSymlinks(root)
	if !valid || root != request.Root || rootError != nil || canonical != root {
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
	if request.Method == "git.read" || request.Method == "git.stat" || request.Method == "git.markerStat" {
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
		if len(children) > 4096 {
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
		if len(service.repositories) >= 4096 {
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
	switch arguments[commandIndex] {
	case "ls-files", "check-attr", "rev-parse", "status", "for-each-ref", "remote", "symbolic-ref", "rev-list", "log", "diff", "cat-file", "show-ref", "check-ref-format", "branch", "switch", "add", "reset", "restore", "clean", "commit", "stash", "apply", "hash-object", "commit-tree", "update-ref", "fetch", "pull", "push", "merge", "ls-remote":
	default:
		return false
	}
	for _, argument := range arguments {
		if strings.ContainsRune(argument, 0) || len(argument) > 65536 {
			return false
		}
		for _, prefix := range []string{"--exec", "--upload-pack", "--receive-pack", "--ext-diff", "--output=", "--git-dir", "--work-tree", "--config-env", "--exec-path"} {
			if strings.HasPrefix(argument, prefix) {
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
