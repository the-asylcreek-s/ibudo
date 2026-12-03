package remotefs

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"testing"
)

// Runs LocalSearch against testdata/gitignore/cases.json, whose expected files come from real
// git (see generate.py). The Swift scanner runs the same file.
func TestLocalSearchMatchesGitIgnore(t *testing.T) {
	data, err := os.ReadFile("testdata/gitignore/cases.json")
	if err != nil {
		t.Fatal(err)
	}
	var fixture struct {
		Cases []struct {
			Name         string
			Repos        []string
			Root         string
			GlobalIgnore *string
			Files        map[string]string
			Expected     []string
		}
	}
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

			root := filepath.Join(work, c.Root)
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
}
