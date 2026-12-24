package remotefs

import (
	"context"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

// testNoise is a noise list as the app sends one.
var testNoise = []string{".git", "node_modules", "vendor", "target"}

type LocalSearchResult struct {
	Records []searchRecord `json:"records"`
	Skipped int            `json:"skipped"`
	Limited int            `json:"limited"`
	Depth   int            `json:"depth"`
	Elapsed int64          `json:"elapsed"`
	Reasons []string       `json:"reasons"`
}

// LocalSearch walks the root once: the reference for what a fresh scan finds, which the incremental
// Index is tested against.
func LocalSearch(ctx context.Context, path string, count, depth, milliseconds int) (LocalSearchResult, string) {
	return localSearch(ctx, path, count, depth, milliseconds, globalIgnoreSet())
}

// localSearch is LocalSearch with the global excludes given, so a test need not set the environment.
func localSearch(ctx context.Context, path string, count, depth, milliseconds int, global *ignoreSet) (LocalSearchResult, string) {
	result := LocalSearchResult{Records: []searchRecord{}, Reasons: []string{}}
	canonical, _, err := LocalPath(path, path)
	if err != nil {
		return result, errorCode(err)
	}
	root, err := os.OpenRoot(canonical)
	if err != nil {
		return result, errorCode(err)
	}
	defer root.Close()
	started := time.Now()
	reasons := map[string]bool{}
	stopped := false
	// Breadth-first: a limited index covers every top-level folder before any folder goes deep.
	type queued struct {
		name   string
		level  int
		ignore *ignoreStack
	}
	queue := []queued{{".", 0, containingIgnoreStack(canonical, global)}}
	scan := func(entry queued) error {
		name, level, ignore := entry.name, entry.level, entry.ignore
		f, err := openLocalDirectory(root, name)
		if err != nil {
			return err
		}
		defer f.Close()
		directory := filepath.Join(canonical, name)
		if level > 0 && pathExists(filepath.Join(directory, ".git")) {
			ignore = repositoryIgnoreStack(directory, global)
		}
		ignore = ignore.withGitignore(directory)
		for {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			if time.Since(started).Milliseconds() > int64(milliseconds) {
				reasons["elapsedTime"] = true
				stopped = true
				return nil
			}
			children, err := f.ReadDir(64)
			if err != nil && err != io.EOF {
				return err
			}
			for _, child := range children {
				if ctx.Err() != nil {
					return ctx.Err()
				}
				if time.Since(started).Milliseconds() > int64(milliseconds) {
					reasons["elapsedTime"] = true
					stopped = true
					return nil
				}
				if strings.HasPrefix(child.Name(), ".") || slices.Contains(testNoise, child.Name()) {
					result.Skipped++
					continue
				}
				if level+1 > depth {
					reasons["depth"] = true
					result.Skipped++
					continue
				}
				if len(result.Records) >= count {
					reasons["recordCount"] = true
					stopped = true
					return nil
				}
				relative := filepath.Join(name, child.Name())
				record, ok := searchEntry(path, relative, child.IsDir(), child.Info, ignore)
				if !ok {
					result.Skipped++
					continue
				}
				result.Records = append(result.Records, record)
				result.Depth = max(result.Depth, level+1)
				if record.Kind == "directory" {
					queue = append(queue, queued{relative, level + 1, ignore.entering(child.Name())})
				}
			}
			if err == io.EOF {
				return nil
			}
		}
	}
	for i := 0; i < len(queue) && !stopped; i++ {
		if err := scan(queue[i]); err != nil {
			if i == 0 || ctx.Err() != nil {
				return result, errorCode(err)
			}
			result.Skipped++
		}
	}
	result.Elapsed = time.Since(started).Milliseconds()
	for _, reason := range []string{"depth", "recordCount", "elapsedTime"} {
		if reasons[reason] {
			result.Reasons = append(result.Reasons, reason)
			result.Limited++
		}
	}
	return result, ""
}
