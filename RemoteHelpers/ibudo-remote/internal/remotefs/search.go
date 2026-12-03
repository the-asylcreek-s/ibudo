package remotefs

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path"
	"strings"
	"time"
)

const maximumSearchQueryBytes = 1024

type searchLimits struct {
	entries, matches, depth int
	duration                time.Duration
}

var remoteSearchLimits = searchLimits{
	entries: 20000, matches: 200, depth: 12, duration: 500 * time.Millisecond,
}

type searchResult struct {
	Paths   []string `json:"paths"`
	Limited bool     `json:"limited"`
}

func search(ctx context.Context, root *os.Root, absolute string, query string, limits searchLimits) (searchResult, error) {
	result := searchResult{Paths: []string{}}
	words := strings.Fields(strings.ToLower(query))
	deadline := time.Now().Add(limits.duration)
	visited, encodedBytes := 0, 64 // Leave room for the response object.
	stop := false
	check := func() error {
		if err := ctx.Err(); err != nil {
			return err
		}
		if time.Now().After(deadline) {
			result.Limited, stop = true, true
		}
		return nil
	}
	// Breadth-first: a limited search covers every top-level folder before any folder goes deep.
	type queued struct {
		relative string
		depth    int
		ignore   *ignoreStack
	}
	global := globalIgnoreSet()
	queue := []queued{{".", 0, containingIgnoreStack(root.Name(), global)}}
	scan := func(entry queued) error {
		relative, depth, ignore := entry.relative, entry.depth, entry.ignore
		if err := check(); err != nil || stop {
			return err
		}
		dir, err := openLocalDirectory(root, relative)
		if err != nil {
			return err
		}
		defer dir.Close()
		directory := path.Join(root.Name(), relative)
		if depth > 0 && pathExists(path.Join(directory, ".git")) {
			ignore = repositoryIgnoreStack(directory, global)
		}
		ignore = ignore.withGitignore(directory)
		for !stop {
			if err := check(); err != nil || stop {
				return err
			}
			children, err := dir.ReadDir(64)
			if err != nil && !errors.Is(err, io.EOF) {
				return err
			}
			for _, child := range children {
				if err := check(); err != nil || stop {
					return err
				}
				if visited == limits.entries {
					result.Limited, stop = true, true
					return nil
				}
				visited++
				name := child.Name()
				relativeChild := path.Join(relative, name)
				absoluteChild := path.Join(absolute, relativeChild)
				if !validPath(absoluteChild) || ignore.isIgnored(name, child.IsDir()) {
					continue
				}
				if child.IsDir() {
					if strings.HasPrefix(name, ".") || LocalNoiseName(name) {
						continue
					}
					if depth >= limits.depth {
						result.Limited = true
					} else {
						queue = append(queue, queued{relativeChild, depth + 1, ignore.entering(name)})
					}
					continue
				}
				if !child.Type().IsRegular() || !matchesSearchName(name, words) {
					continue
				}
				encoded, _ := json.Marshal(absoluteChild)
				encodedBytes += len(encoded) + 1
				if len(result.Paths) == limits.matches || encodedBytes > MaximumPayloadBytes {
					result.Limited, stop = true, true
					return nil
				}
				result.Paths = append(result.Paths, absoluteChild)
			}
			if errors.Is(err, io.EOF) {
				break
			}
		}
		return nil
	}
	for i := 0; i < len(queue) && !stop; i++ {
		if err := scan(queue[i]); err != nil {
			if i == 0 || ctx.Err() != nil {
				return result, err
			}
			result.Limited = true
		}
	}
	return result, check()
}

func matchesSearchName(name string, words []string) bool {
	name = strings.ToLower(name)
	for _, word := range words {
		rest := name
		for _, char := range word {
			index := strings.IndexRune(rest, char)
			if index < 0 {
				return false
			}
			rest = rest[index+len(string(char)):]
		}
	}
	return true
}
