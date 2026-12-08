package git

import (
	"context"
	"encoding/json"
	"ibudo-remote/gitrepository"
	"path/filepath"
	"strings"

	"ibudo-terminal-server/internal/files"
)

type hostGitWatchResult struct {
	After         []uint64 `json:"after"`
	Changed       bool     `json:"changed"`
	DroppedDetail bool     `json:"droppedDetail"`
}

func (g *Service) watchRoots(ctx context.Context, repository, root string) ([]string, string) {
	if !g.Executor.ValidateBinding(repository, root) {
		return nil, "invalid_repository"
	}
	roots := []string{root}
	for _, argument := range []string{"--absolute-git-dir", "--git-common-dir"} {
		var output strings.Builder
		result := g.Executor.Execute(ctx, gitrepository.Request{Method: "git.run", Repository: repository, Root: root, Arguments: []string{"rev-parse", "--path-format=absolute", argument}, TimeoutMS: 5000, StdoutLimit: 16384}, nil, func(e gitrepository.Event) error {
			if e.Kind == "stdout" {
				output.Write(e.Data)
			}
			return nil
		})
		path := strings.TrimSuffix(output.String(), "\n")
		if result.ExitCode != 0 || result.Code != "" || result.StdoutTruncated || !filepath.IsAbs(path) {
			return nil, "invalid_repository"
		}
		canonical, err := filepath.EvalSymlinks(path)
		if err != nil {
			return nil, "invalid_repository"
		}
		roots = append(roots, canonical)
	}
	return roots, ""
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
		value any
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
		var snapshot struct {
			After   uint64 `json:"after"`
			Changed bool   `json:"changed"`
		}
		encoded, _ := json.Marshal(reply.value)
		_ = json.Unmarshal(encoded, &snapshot)
		result.After[reply.index] = snapshot.After
		if snapshot.Changed {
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
	for index, root := range current {
		if root != roots[index] {
			result.Changed = true
			result.After = nil
		}
	}
	return result, ""
}
