package remotegit

import (
	"bytes"
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"testing"
)

func TestExecuteStagesAndUnstagesLiteralFileAndFolderPaths(t *testing.T) {
	t.Parallel()
	for _, test := range []struct {
		name  string
		paths []string
	}{
		{"file", []string{"single*.txt"}},
		{"literal-magic-file", []string{":(literal)magic.txt"}},
		{"folder", []string{"folder/a?.txt", "folder/new file.txt"}},
	} {
		t.Run(test.name, func(t *testing.T) {
			root := fixture(t)
			git(t, root, "init", ".")
			write := func(path, content string) {
				t.Helper()
				if err := os.MkdirAll(filepath.Dir(filepath.Join(root, path)), 0700); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(filepath.Join(root, path), []byte(content), 0600); err != nil {
					t.Fatal(err)
				}
			}
			tracked := []string{
				"single*.txt", "single-decoy.txt", ":(literal)magic.txt", "magic.txt",
				"folder/a?.txt", "folder/ab.txt", "outside.txt",
			}
			for _, path := range tracked {
				write(path, "before\n")
			}
			git(t, root, "add", "--all")
			git(t, root, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-m", "fixture")
			for _, path := range append(tracked, "folder/new file.txt") {
				write(path, "after\n")
			}
			service := newTestService()
			binding := service.discover(context.Background(), root).Repositories[0]
			for _, command := range []string{"add", "reset"} {
				if command == "reset" {
					git(t, root, "add", "--", "outside.txt")
				}
				var stderr bytes.Buffer
				result := service.Execute(context.Background(), Request{
					Method: "git.run", Repository: binding.Token, Root: binding.Root,
					Arguments: append([]string{"--literal-pathspecs", command, "--"}, test.paths...),
					TimeoutMS: 5000, StdoutLimit: 16384, StderrLimit: 16384,
				}, nil, func(event Event) error {
					if event.Kind == "stderr" {
						stderr.Write(event.Data)
					}
					return nil
				})
				if result.ExitCode != 0 || !result.DidStart {
					t.Fatalf("%s: %+v: %s", command, result, stderr.String())
				}
				output, err := exec.Command("git", "-C", root, "diff", "--cached", "--name-only", "-z").Output()
				if err != nil {
					t.Fatal(err)
				}
				expected := "outside.txt\x00"
				if command == "add" {
					paths := append([]string(nil), test.paths...)
					sort.Strings(paths)
					expected = strings.Join(paths, "\x00") + "\x00"
				}
				if string(output) != expected {
					t.Fatalf("%s staged paths: %q, want %q", command, output, expected)
				}
			}
			for _, path := range append(tracked, "folder/new file.txt") {
				content, err := os.ReadFile(filepath.Join(root, path))
				if err != nil || string(content) != "after\n" {
					t.Fatalf("working tree changed for %s: %q, %v", path, content, err)
				}
			}
		})
	}
}

func TestLiteralPathspecOptionPreservesCommandRestrictions(t *testing.T) {
	t.Parallel()
	for _, arguments := range [][]string{
		{}, {"--literal-pathspecs"}, {"--literal-pathspecs", "--literal-pathspecs", "add"},
		{"--no-optional-locks", "add"}, {"--literal-pathspecs", "config", "user.name", "Changed"},
		{"--literal-pathspecs", "-C", "/elsewhere", "add"},
		{"--literal-pathspecs", "add", "--git-dir=/elsewhere"},
		{"--literal-pathspecs", "add", "--", "nul\x00path"},
	} {
		if validArguments(arguments) {
			t.Errorf("accepted unsupported arguments: %q", arguments)
		}
	}
}

func TestExecuteRevertsOnlySelectedUnstagedPaths(t *testing.T) {
	t.Parallel()
	root := fixture(t)
	git(t, root, "init", ".")
	write := func(path, content string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(root, path), []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write("tracked*.txt", "staged\n")
	git(t, root, "add", "--all")
	write("tracked*.txt", "unstaged\n")
	write("tracked-decoy.txt", "keep\n")
	write("untracked?.txt", "delete\n")
	write("untracked-decoy.txt", "keep\n")
	service := newTestService()
	binding := service.discover(context.Background(), root).Repositories[0]
	for _, arguments := range [][]string{
		{"--literal-pathspecs", "restore", "--worktree", "--", "tracked*.txt"},
		{"--literal-pathspecs", "clean", "-f", "--", "untracked?.txt"},
	} {
		result := service.Execute(context.Background(), Request{
			Method: "git.run", Repository: binding.Token, Root: binding.Root, Arguments: arguments,
			TimeoutMS: 5000, StdoutLimit: 16384, StderrLimit: 16384,
		}, nil, func(Event) error { return nil })
		if result.ExitCode != 0 || !result.DidStart {
			t.Fatalf("%v failed: %+v", arguments, result)
		}
	}
	for path, expected := range map[string]string{
		"tracked*.txt": "staged\n", "tracked-decoy.txt": "keep\n", "untracked-decoy.txt": "keep\n",
	} {
		content, err := os.ReadFile(filepath.Join(root, path))
		if err != nil || string(content) != expected {
			t.Fatalf("%s: %q, %v", path, content, err)
		}
	}
	if _, err := os.Stat(filepath.Join(root, "untracked?.txt")); !os.IsNotExist(err) {
		t.Fatalf("untracked file was not deleted: %v", err)
	}
	staged, err := exec.Command("git", "-C", root, "show", ":tracked*.txt").Output()
	if err != nil || string(staged) != "staged\n" {
		t.Fatalf("staged content changed: %q, %v", staged, err)
	}
}
