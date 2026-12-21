package git

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// settledCursor returns a cursor past the events the repository's setup already produced.
func settledCursor(t *testing.T, g *Service, token, root string) []uint64 {
	t.Helper()
	first, code := g.watch(context.Background(), Request{Repository: token, Root: root})
	if code != "" {
		t.Fatal(code)
	}
	return settle(t, g, token, root, first.(hostGitWatchResult).After)
}

func TestLocalGitWatchNamesTheSavedFile(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	file := filepath.Join(repo.Root, "src", "a.go")
	if err := os.MkdirAll(filepath.Dir(file), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(file, []byte("one\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	cursor := settledCursor(t, g, repo.Token, repo.Root)
	saves := map[string]func(){
		"in place": func() {
			if err := os.WriteFile(file, []byte("two\n"), 0o644); err != nil {
				t.Fatal(err)
			}
		},
		"atomic rename": func() {
			temporary := file + ".tmp"
			if err := os.WriteFile(temporary, []byte("three\n"), 0o644); err != nil {
				t.Fatal(err)
			}
			if err := os.Rename(temporary, file); err != nil {
				t.Fatal(err)
			}
		},
	}
	for _, name := range []string{"in place", "atomic rename"} {
		saves[name]()
		// An atomic save also names its temporary file; neither names a directory.
		want := []string{"src/a.go"}
		if name == "atomic rename" {
			want = []string{"src/a.go", "src/a.go.tmp"}
		}
		// A busy machine can deliver the rename's event in the next reply, so read until both arrive.
		var paths []string
		deadline := time.Now().Add(5 * time.Second)
		for !slices.Equal(paths, want) && time.Now().Before(deadline) {
			ctx, cancel := context.WithDeadline(context.Background(), deadline)
			reply, code := g.watch(ctx, Request{Repository: repo.Token, Root: repo.Root, After: cursor})
			cancel()
			if code != "" {
				t.Fatalf("%s: %s", name, code)
			}
			result := reply.(hostGitWatchResult)
			t.Logf("%s: %+v", name, result)
			paths = append(paths, result.Paths...)
			slices.Sort(paths)
			paths = slices.Compact(paths)
			cursor = result.After
		}
		if !slices.Equal(paths, want) {
			t.Fatalf("%s: paths %v, want %v", name, paths, want)
		}
		cursor = settle(t, g, repo.Token, repo.Root, cursor)
	}
}

func TestLocalGitWatchDoesNotNameAGitattributesChange(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	cursor := settledCursor(t, g, repo.Token, repo.Root)
	// It changes how other files diff, so the reply must not scope the refresh to it.
	if err := os.WriteFile(filepath.Join(repo.Root, ".gitattributes"), []byte("*.txt -diff\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(5 * time.Second)
	ctx, cancel := context.WithDeadline(context.Background(), deadline)
	defer cancel()
	for {
		reply, code := g.watch(ctx, Request{Repository: repo.Token, Root: repo.Root, After: cursor})
		if code != "" {
			t.Fatal(code)
		}
		result := reply.(hostGitWatchResult)
		if slices.Contains(result.Roles, "workingTree") {
			if len(result.Paths) != 0 {
				t.Fatalf("paths %v, want none", result.Paths)
			}
			return
		}
		cursor = result.After
	}
}

// settle drains the events after cursor and returns the cursor past them.
func settle(t *testing.T, g *Service, token, root string, cursor []uint64) []uint64 {
	t.Helper()
	for {
		ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
		next, code := g.watch(ctx, Request{Repository: token, Root: root, After: cursor})
		cancel()
		if code == "cancelled" {
			return cursor
		}
		if code != "" {
			t.Fatal(code)
		}
		cursor = next.(hostGitWatchResult).After
	}
}

func TestGitWatchReplyOmitsPathsWhenAnythingMayHaveChanged(t *testing.T) {
	t.Parallel()
	data, err := json.Marshal(hostGitWatchResult{After: []uint64{1}, Roles: []string{"workingTree"}})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(data), "paths") {
		t.Fatalf("an unscoped reply must not carry paths: %s", data)
	}
}
