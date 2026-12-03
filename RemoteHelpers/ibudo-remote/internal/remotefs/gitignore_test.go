package remotefs

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

type gitIgnoreCase struct {
	Name         string
	Repos        []string
	Root         string
	GlobalIgnore *string
	Files        map[string]string
	Expected     []string
}

// forEachGitIgnoreCase builds each case of testdata/gitignore/cases.json, whose expected files
// come from real git (see generate.py). The Swift scanner runs the same file.
func forEachGitIgnoreCase(t *testing.T, check func(t *testing.T, root string, c gitIgnoreCase)) {
	data, err := os.ReadFile("testdata/gitignore/cases.json")
	if err != nil {
		t.Fatal(err)
	}
	var fixture struct{ Cases []gitIgnoreCase }
	if err := json.Unmarshal(data, &fixture); err != nil {
		t.Fatal(err)
	}
	for _, c := range fixture.Cases {
		t.Run(c.Name, func(t *testing.T) {
			directory := t.TempDir()
			work := filepath.Join(directory, "work")
			for _, repo := range c.Repos {
				if err := os.MkdirAll(filepath.Join(work, repo, ".git"), 0700); err != nil {
					t.Fatal(err)
				}
			}
			for path, contents := range c.Files {
				writeSearchFile(t, filepath.Join(work, path))
				if err := os.WriteFile(filepath.Join(work, path), []byte(contents), 0600); err != nil {
					t.Fatal(err)
				}
			}
			configHome := filepath.Join(directory, "config")
			t.Setenv("XDG_CONFIG_HOME", configHome)
			if c.GlobalIgnore != nil {
				writeSearchFile(t, filepath.Join(configHome, "git", "ignore"))
				if err := os.WriteFile(filepath.Join(configHome, "git", "ignore"), []byte(*c.GlobalIgnore), 0600); err != nil {
					t.Fatal(err)
				}
			}
			check(t, filepath.Join(work, c.Root), c)
		})
	}
}

func TestLocalSearchMatchesGitIgnore(t *testing.T) {
	forEachGitIgnoreCase(t, func(t *testing.T, root string, c gitIgnoreCase) {
		result, code := LocalSearch(context.Background(), root, 50000, 32, 5000)
		if code != "" {
			t.Fatal(code)
		}
		files := []string{}
		for _, record := range result.Records {
			if record.Kind == "file" {
				relative, _ := filepath.Rel(root, record.Path)
				files = append(files, relative)
			}
		}
		slices.Sort(files)
		if !slices.Equal(files, c.Expected) {
			t.Fatalf("files %q, git shows %q", files, c.Expected)
		}
	})
}

// The SSH query-time walker must agree with LocalSearch. Unlike LocalSearch it does not skip
// dotfiles, so those are dropped from its result before comparing.
func TestSearchMatchesGitIgnore(t *testing.T) {
	forEachGitIgnoreCase(t, func(t *testing.T, root string, c gitIgnoreCase) {
		handle, err := os.OpenRoot(root)
		if err != nil {
			t.Fatal(err)
		}
		defer handle.Close()
		limits := searchLimits{entries: 100000, matches: 100000, depth: 32, duration: time.Minute}
		result, err := search(context.Background(), handle, root, "", limits)
		if err != nil || result.Limited {
			t.Fatalf("search %+v, %v", result, err)
		}
		files := []string{}
		for _, found := range result.Paths {
			relative, _ := filepath.Rel(root, found)
			if !slices.ContainsFunc(strings.Split(relative, "/"), func(part string) bool { return strings.HasPrefix(part, ".") }) {
				files = append(files, relative)
			}
		}
		slices.Sort(files)
		if !slices.Equal(files, c.Expected) {
			t.Fatalf("files %q, git shows %q", files, c.Expected)
		}
	})
}

func TestSearchDoesNotWalkIgnoredFolders(t *testing.T) {
	absolute := t.TempDir()
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(absolute, "no-config"))
	if err := os.Mkdir(filepath.Join(absolute, ".git"), 0700); err != nil {
		t.Fatal(err)
	}
	writeSearchFile(t, filepath.Join(absolute, ".gitignore"))
	if err := os.WriteFile(filepath.Join(absolute, ".gitignore"), []byte("big*/\n"), 0600); err != nil {
		t.Fatal(err)
	}
	for _, folder := range []string{"big1", "big2", "big3"} {
		for i := 0; i < 30; i++ {
			writeSearchFile(t, filepath.Join(absolute, folder, fmt.Sprintf("needle-%02d", i)))
		}
	}
	writeSearchFile(t, filepath.Join(absolute, "ok", "sub", "needle-ok"))
	root, err := os.OpenRoot(absolute)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()

	// Walking any ignored folder would use up the entry budget before ok/sub is reached.
	result, err := search(context.Background(), root, absolute, "needle", searchLimits{10, 50, 10, time.Second})
	if err != nil || result.Limited || !slices.Equal(result.Paths, []string{filepath.Join(absolute, "ok", "sub", "needle-ok")}) {
		t.Fatalf("search %+v, %v", result, err)
	}
}
