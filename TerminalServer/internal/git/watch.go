package git

import (
	"context"
	"errors"
	"ibudo-remote/gitrepository"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"ibudo-terminal-server/internal/files"
)

type hostGitWatchResult struct {
	After         []uint64 `json:"after"`
	Changed       bool     `json:"changed"`
	DroppedDetail bool     `json:"droppedDetail"`
}

// watchRoots lists the directories one git.watch covers: the working tree, plus
// the git directory and the common directory when the recursive watch of the
// working tree does not already reach them. A linked worktree keeps both outside
// its root; an ordinary repository keeps both inside it.
func (g *Service) watchRoots(ctx context.Context, repository, root string) ([]string, string) {
	if !g.Executor.ValidateBinding(repository, root) {
		return nil, "invalid_repository"
	}
	gitDir, commonDir, ok := g.gitDirectories(ctx, repository, root)
	if !ok {
		return nil, "invalid_repository"
	}
	covered := root
	if canonical, err := filepath.EvalSymlinks(root); err == nil {
		covered = canonical
	}
	roots := []string{root}
	if !isWithin(covered, gitDir) {
		roots = append(roots, gitDir)
	}
	if commonDir != gitDir && !isWithin(covered, commonDir) {
		roots = append(roots, commonDir)
	}
	return roots, ""
}

func isWithin(root, path string) bool {
	return strings.HasPrefix(path, strings.TrimSuffix(root, "/")+"/")
}

// gitDirectories returns the canonical git directory and common directory. An
// ordinary repository (a .git directory that is not a linked worktree's) needs
// no git process; anything else asks one git for both.
func (g *Service) gitDirectories(ctx context.Context, repository, root string) (gitDir, commonDir string, ok bool) {
	dotGit := filepath.Join(root, ".git")
	if info, err := os.Lstat(dotGit); err == nil && info.IsDir() {
		if _, err := os.Lstat(filepath.Join(dotGit, "commondir")); errors.Is(err, os.ErrNotExist) {
			canonical, err := filepath.EvalSymlinks(dotGit)
			return canonical, canonical, err == nil
		}
	}
	var output strings.Builder
	result := g.Executor.Execute(ctx, gitrepository.Request{Method: "git.run", Repository: repository, Root: root, Arguments: []string{"rev-parse", "--path-format=absolute", "--absolute-git-dir", "--git-common-dir"}, TimeoutMS: 5000, StdoutLimit: 16384}, nil, func(e gitrepository.Event) error {
		if e.Kind == "stdout" {
			output.Write(e.Data)
		}
		return nil
	})
	lines := strings.Split(strings.TrimSuffix(output.String(), "\n"), "\n")
	if result.ExitCode != 0 || result.Code != "" || result.StdoutTruncated || len(lines) != 2 ||
		!filepath.IsAbs(lines[0]) || !filepath.IsAbs(lines[1]) {
		return "", "", false
	}
	gitDir, err := filepath.EvalSymlinks(lines[0])
	if err != nil {
		return "", "", false
	}
	commonDir, err = filepath.EvalSymlinks(lines[1])
	return gitDir, commonDir, err == nil
}

func (g *Service) watch(ctx context.Context, r Request) (any, string) {
	roots, code := g.watchRoots(ctx, r.Repository, r.Root)
	if code != "" {
		return nil, code
	}
	if len(r.After) != 0 && len(r.After) != len(roots) {
		return nil, "stale_cursor"
	}
	cursors := make([]uint64, len(roots))
	copy(cursors, r.After)
	result := hostGitWatchResult{After: cursors, DroppedDetail: true}
	type response struct {
		index int
		value files.WatchResult
		code  string
	}
	responses := make(chan response, len(roots))
	waitCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	for index, root := range roots {
		go func() {
			value, code := files.Wait(waitCtx, root, cursors[index])
			responses <- response{index, value, code}
		}()
	}
	for range roots {
		reply := <-responses
		if reply.code != "" {
			if reply.code != "cancelled" {
				cancel()
				code = reply.code
			}
			continue
		}
		result.After[reply.index] = reply.value.After
		if reply.value.Changed {
			result.Changed = true
			cancel()
		}
	}
	if ctx.Err() != nil {
		return nil, "cancelled"
	}
	if code != "" {
		return nil, code
	}
	current, code := g.watchRoots(ctx, r.Repository, r.Root)
	if code != "" {
		return nil, code
	}
	if !slices.Equal(current, roots) {
		result.Changed = true
		result.After = nil
	}
	return result, ""
}
