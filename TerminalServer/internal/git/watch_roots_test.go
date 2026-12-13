package git

import (
	"context"
	"os/exec"
	"path/filepath"
	"testing"
	"time"

	"ibudo-remote/gitrepository"
)

func bindRepository(t *testing.T, g *Service, cwd string) gitrepository.Repository {
	t.Helper()
	result := g.Executor.Execute(context.Background(), gitrepository.Request{Method: "git.discover", CWD: cwd}, nil, func(gitrepository.Event) error { return nil })
	if len(result.Repositories) != 1 {
		t.Fatalf("discover: %+v", result)
	}
	return result.Repositories[0]
}

func TestHostGitWatchRootsOmitDirectoriesTheWorkingTreeCovers(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	roots, code := g.watchRoots(context.Background(), repo.Token, repo.Root)
	if code != "" || len(roots) != 1 || roots[0] != repo.Root {
		t.Fatalf("an ordinary repository needs only its root: %v %s", roots, code)
	}
}

func TestHostGitWatchRootsOfASeparateGitDirectory(t *testing.T) {
	t.Parallel()
	g := New()
	t.Cleanup(g.Executor.Close)
	root, gitDir := t.TempDir(), filepath.Join(t.TempDir(), "elsewhere.git")
	if output, err := exec.Command("git", "init", "--separate-git-dir", gitDir, root).CombinedOutput(); err != nil {
		t.Fatalf("init: %s %v", output, err)
	}
	root, _ = filepath.EvalSymlinks(root)
	gitDir, _ = filepath.EvalSymlinks(gitDir)
	repo := bindRepository(t, g, root)
	// .git is a file here, so git answers; the git directory is outside the root
	// and equal to the common directory, which is listed once.
	roots, code := g.watchRoots(context.Background(), repo.Token, repo.Root)
	if code != "" || len(roots) != 2 || roots[0] != repo.Root || roots[1] != gitDir {
		t.Fatalf("roots = %v (%s), want the root and %s", roots, code, gitDir)
	}
}

func TestHostGitWatchRootsMatchWhetherGitOrTheFastPathAnswers(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	fast, common, ok := g.gitDirectories(context.Background(), repo.Token, repo.Root)
	if !ok || fast != common || fast != filepath.Join(repo.Root, ".git") {
		t.Fatalf("fast path: %q %q %v", fast, common, ok)
	}
	// Ask git instead, as the linked worktree and separate-directory cases do.
	output, err := exec.Command("git", "-C", repo.Root, "rev-parse", "--path-format=absolute", "--absolute-git-dir", "--git-common-dir").Output()
	if err != nil {
		t.Fatal(err)
	}
	want := fast + "\n" + common + "\n"
	if string(output) != want {
		t.Fatalf("git says %q, the fast path says %q", output, want)
	}
}

func TestHostGitWatchWakesOnAGitDirectoryChangeInsideTheWorkingTree(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	if output, err := exec.Command("git", "-C", repo.Root, "-c", "user.name=Test", "-c", "user.email=test@example.com",
		"commit", "--allow-empty", "-m", "initial").CombinedOutput(); err != nil {
		t.Fatalf("commit: %s %v", output, err)
	}
	// The root alone is watched, so a ref written under .git must reach it.
	first, code := g.watch(context.Background(), Request{Repository: repo.Token, Root: repo.Root})
	if code != "" {
		t.Fatal(code)
	}
	cursor := first.(hostGitWatchResult).After
	for { // replayed events from the setup
		ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
		next, code := g.watch(ctx, Request{Repository: repo.Token, Root: repo.Root, After: cursor})
		cancel()
		if code == "cancelled" {
			break
		}
		if code != "" {
			t.Fatal(code)
		}
		cursor = next.(hostGitWatchResult).After
	}
	if output, err := exec.Command("git", "-C", repo.Root, "branch", "inside-the-root").CombinedOutput(); err != nil {
		t.Fatalf("branch: %s %v", output, err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	next, code := g.watch(ctx, Request{Repository: repo.Token, Root: repo.Root, After: cursor})
	if code != "" || !next.(hostGitWatchResult).Changed {
		t.Fatalf("a branch created under .git was missed: %v %s", next, code)
	}
}

func BenchmarkGitWatchRoots(b *testing.B) {
	g := New()
	b.Cleanup(g.Executor.Close)
	root := b.TempDir()
	if output, err := exec.Command("git", "init", root).CombinedOutput(); err != nil {
		b.Fatalf("init: %s %v", output, err)
	}
	root, _ = filepath.EvalSymlinks(root)
	result := g.Executor.Execute(context.Background(), gitrepository.Request{Method: "git.discover", CWD: root}, nil, func(gitrepository.Event) error { return nil })
	repo := result.Repositories[0]
	b.ResetTimer()
	for range b.N {
		if _, code := g.watchRoots(context.Background(), repo.Token, repo.Root); code != "" {
			b.Fatal(code)
		}
	}
}
