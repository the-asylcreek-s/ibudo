package git

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"ibudo-terminal-server/internal/files"
)

func TestWatchClassifierRoles(t *testing.T) {
	t.Parallel()
	ordinary := watchClassifier{root: "/r", gitDir: "/r/.git", commonDir: "/r/.git"}
	ordinaryMetadata := watchClassifier{gitDir: "/r/.git", commonDir: "/r/.git", metadata: true}
	linked := watchClassifier{root: "/w", gitDir: "/r/.git/worktrees/w", commonDir: "/r/.git"}
	cases := []struct {
		name       string
		classifier watchClassifier
		path       string
		want       watchRole
	}{
		{"head", ordinary, "/r/.git/HEAD", roleHead},
		{"head lock", ordinary, "/r/.git/HEAD.lock", roleIgnored},
		{"branch", ordinary, "/r/.git/refs/heads/main", roleRefs},
		{"nested branch", ordinary, "/r/.git/refs/heads/feature/x", roleRefs},
		{"remote ref", ordinary, "/r/.git/refs/remotes/origin/main", roleRefs},
		{"tag", ordinary, "/r/.git/refs/tags/v1", roleIgnored},
		{"ref lock", ordinary, "/r/.git/refs/heads/main.lock", roleIgnored},
		{"packed refs", ordinary, "/r/.git/packed-refs", rolePackedRefs},
		{"packed refs lock", ordinary, "/r/.git/packed-refs.lock", roleIgnored},
		{"config", ordinary, "/r/.git/config", roleConfig},
		{"config lock", ordinary, "/r/.git/config.lock", roleIgnored},
		{"worktree config", ordinary, "/r/.git/config.worktree", roleConfig},
		{"index", ordinary, "/r/.git/index", roleIndex},
		{"index lock", ordinary, "/r/.git/index.lock", roleIgnored},
		{"index in metadata scope", ordinaryMetadata, "/r/.git/index", roleIgnored},
		{"stash ref", ordinary, "/r/.git/refs/stash", roleStash},
		{"stash log", ordinary, "/r/.git/logs/refs/stash", roleStash},
		{"exclude", ordinary, "/r/.git/info/exclude", roleWorkingTree},
		{"exclude in metadata scope", ordinaryMetadata, "/r/.git/info/exclude", roleWorkingTree},
		{"objects", ordinary, "/r/.git/objects/ab/cdef", roleIgnored},
		{"head log", ordinary, "/r/.git/logs/HEAD", roleIgnored},
		{"branch log", ordinary, "/r/.git/logs/refs/heads/main", roleIgnored},
		{"fetch head", ordinary, "/r/.git/FETCH_HEAD", roleIgnored},
		{"orig head", ordinary, "/r/.git/ORIG_HEAD", roleIgnored},
		{"merge head", ordinary, "/r/.git/MERGE_HEAD", roleIgnored},
		{"rebase", ordinary, "/r/.git/rebase-merge/done", roleIgnored},
		{"hook", ordinary, "/r/.git/hooks/pre-commit", roleIgnored},
		{"other worktree head", ordinary, "/r/.git/worktrees/w/HEAD", roleConfig},
		{"other worktree head lock", ordinary, "/r/.git/worktrees/w/HEAD.lock", roleIgnored},
		{"other worktree moves", ordinary, "/r/.git/worktrees/w/gitdir", roleConfig},
		{"worktree added or removed", ordinary, "/r/.git/worktrees/w", roleConfig},
		{"first or last worktree", ordinary, "/r/.git/worktrees", roleConfig},
		{"other worktree index", ordinary, "/r/.git/worktrees/w/index", roleIgnored},
		{"other worktree log", ordinary, "/r/.git/worktrees/w/logs/HEAD", roleIgnored},
		{"other worktree orig head", ordinary, "/r/.git/worktrees/w/ORIG_HEAD", roleIgnored},
		{"working tree", ordinary, "/r/src/main.go", roleWorkingTree},
		{"working tree lock file", ordinary, "/r/build.lock", roleWorkingTree},
		{"working tree root", ordinary, "/r", roleWorkingTree},
		{"git directory itself", ordinary, "/r/.git", roleUnclassifiable},
		{"outside every root", ordinary, "/elsewhere/file", roleUnclassifiable},
		{"working tree path in metadata scope", ordinaryMetadata, "/r/src/main.go", roleUnclassifiable},
		{"similar prefix", ordinary, "/r/.github/x", roleWorkingTree},
		{"linked head", linked, "/r/.git/worktrees/w/HEAD", roleHead},
		{"linked index", linked, "/r/.git/worktrees/w/index", roleIndex},
		{"linked worktree config", linked, "/r/.git/worktrees/w/config.worktree", roleConfig},
		{"linked log", linked, "/r/.git/worktrees/w/logs/HEAD", roleIgnored},
		{"linked orig head", linked, "/r/.git/worktrees/w/ORIG_HEAD", roleIgnored},
		{"linked shared branch", linked, "/r/.git/refs/heads/main", roleRefs},
		{"linked shared config", linked, "/r/.git/config", roleConfig},
		{"main worktree head", linked, "/r/.git/HEAD", roleConfig},
		{"sibling worktree head", linked, "/r/.git/worktrees/x/HEAD", roleConfig},
		{"sibling worktree index", linked, "/r/.git/worktrees/x/index", roleIgnored},
		{"main worktree index is not ours", linked, "/r/.git/index", roleIgnored},
		{"linked working tree", linked, "/w/src/main.go", roleWorkingTree},
	}
	for _, tc := range cases {
		if got := tc.classifier.classify(tc.path); got != tc.want {
			t.Errorf("%s: classify(%q) = %q, want %q", tc.name, tc.path, got, tc.want)
		}
	}
}

// scriptedWait answers each call with the next step; once they run out it blocks
// until the poll ends, as a quiet root does.
func scriptedWait(steps ...files.WatchResult) (func(context.Context, string, uint64) (files.WatchResult, string), func() int) {
	var mu sync.Mutex
	calls := 0
	wait := func(ctx context.Context, _ string, _ uint64) (files.WatchResult, string) {
		mu.Lock()
		call := calls
		calls++
		mu.Unlock()
		if call < len(steps) {
			return steps[call], ""
		}
		<-ctx.Done()
		return files.WatchResult{}, "cancelled"
	}
	return wait, func() int { mu.Lock(); defer mu.Unlock(); return calls }
}

func watchEvents(after uint64, paths ...string) files.WatchResult {
	result := files.WatchResult{After: after, Changed: true}
	for index, path := range paths {
		result.Events = append(result.Events, files.WatchEvent{ID: after - uint64(len(paths)-1-index), Path: path})
	}
	return result
}

func TestHostGitWatchNoiseDoesNotAnswerThePoll(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	gitDir := filepath.Join(repo.Root, ".git")
	wait, calls := scriptedWait(
		watchEvents(6, filepath.Join(gitDir, "objects", "ab", "cd"), filepath.Join(gitDir, "logs", "HEAD"), filepath.Join(gitDir, "index.lock")),
		watchEvents(8, filepath.Join(gitDir, "FETCH_HEAD"), filepath.Join(gitDir, "refs", "heads", "main")),
	)
	g.waitEvents = wait
	reply, code := g.watch(t.Context(), Request{Repository: repo.Token, Root: repo.Root, After: []uint64{5}, Scope: watchScopeMetadata})
	if code != "" {
		t.Fatal(code)
	}
	result := reply.(hostGitWatchResult)
	if !result.Changed || result.DroppedDetail || !slices.Equal(result.Roles, []string{"refs"}) || !slices.Equal(result.After, []uint64{8}) || calls() != 2 {
		t.Fatalf("result %+v after %d waits", result, calls())
	}
}

func TestHostGitWatchPollEndsUnchangedAtTheBoundWithTheAdvancedCursor(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	wait, _ := scriptedWait(watchEvents(6, filepath.Join(repo.Root, ".git", "objects", "ab", "cd")))
	g.waitEvents = wait
	g.pollBound = 50 * time.Millisecond
	reply, code := g.watch(t.Context(), Request{Repository: repo.Token, Root: repo.Root, After: []uint64{5}, Scope: watchScopeMetadata})
	if code != "" {
		t.Fatal(code)
	}
	result := reply.(hostGitWatchResult)
	if result.Changed || result.DroppedDetail || !slices.Equal(result.After, []uint64{6}) {
		t.Fatalf("result %+v", result)
	}
	encoded, _ := json.Marshal(result)
	if !strings.Contains(string(encoded), `"roles":[]`) {
		t.Fatalf("roles must be an empty array: %s", encoded)
	}
}

func TestHostGitWatchDropsDetailOnRescanAndUnclassifiablePaths(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	for _, step := range []files.WatchResult{
		{After: 9, Changed: true, Rescan: true},
		watchEvents(9, "/elsewhere/file"),
	} {
		wait, _ := scriptedWait(step)
		g.waitEvents = wait
		reply, code := g.watch(t.Context(), Request{Repository: repo.Token, Root: repo.Root, After: []uint64{5}})
		if code != "" {
			t.Fatal(code)
		}
		result := reply.(hostGitWatchResult)
		if !result.Changed || !result.DroppedDetail || len(result.Roles) != 0 || !slices.Equal(result.After, []uint64{9}) {
			t.Fatalf("result %+v", result)
		}
	}
}

func TestHostGitWatchRejectsAnUnknownScope(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	if _, code := g.watch(t.Context(), Request{Repository: repo.Token, Root: repo.Root, Scope: "everything"}); code != "invalid_request" {
		t.Fatalf("code = %q", code)
	}
}

var realGit = sync.OnceValue(func() string {
	output, err := exec.Command("xcrun", "--find", "git").Output()
	if err != nil {
		return "git"
	}
	return strings.TrimSpace(string(output))
})

func runGit(t *testing.T, root string, args ...string) {
	t.Helper()
	cmd := exec.Command(realGit(), append([]string{"-C", root, "-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"}, args...)...)
	cmd.Env = append(os.Environ(), "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_NOSYSTEM=1")
	if output, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("git %v: %s %v", args, output, err)
	}
}

// pollUntil polls until a poll reports the role, and returns every role seen. The
// act that should produce it has already run, and the cursor replays its events.
func pollUntil(t *testing.T, g *Service, repo Request, want string) map[string]bool {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
	defer cancel()
	seen := map[string]bool{}
	for !seen[want] {
		reply, code := g.watch(ctx, repo)
		if code != "" {
			t.Fatalf("watch: %s (roles so far %v)", code, seen)
		}
		result := reply.(hostGitWatchResult)
		if result.After == nil || result.DroppedDetail {
			t.Fatalf("unexpected full refresh: %+v", result)
		}
		for _, role := range result.Roles {
			seen[role] = true
		}
		repo.After = result.After
	}
	return seen
}

func TestHostGitWatchRolesFromRealGit(t *testing.T) {
	t.Parallel()
	write := func(t *testing.T, root, name, content string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(root, name), []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	cases := []struct {
		name, scope, want string
		unwanted          string
		act               func(t *testing.T, root string)
	}{
		{"commit", watchScopeAll, "refs", "", func(t *testing.T, root string) {
			runGit(t, root, "commit", "--allow-empty", "-m", "next")
		}},
		{"checkout -b", watchScopeMetadata, "head", "", func(t *testing.T, root string) {
			runGit(t, root, "checkout", "-b", "feature")
		}},
		{"stash push", watchScopeMetadata, "stash", "", func(t *testing.T, root string) {
			write(t, root, "a.txt", "changed")
			runGit(t, root, "stash", "push")
		}},
		{"remote add", watchScopeMetadata, "config", "", func(t *testing.T, root string) {
			runGit(t, root, "remote", "add", "origin", "https://example.com/x.git")
		}},
		{"add", watchScopeAll, "index", "", func(t *testing.T, root string) {
			write(t, root, "b.txt", "b")
			runGit(t, root, "add", "b.txt")
		}},
		{"working tree write", watchScopeAll, "workingTree", "", func(t *testing.T, root string) {
			write(t, root, "b.txt", "b")
		}},
		{"working tree write under metadata", watchScopeMetadata, "refs", "workingTree", func(t *testing.T, root string) {
			write(t, root, "b.txt", "b")
			runGit(t, root, "branch", "sentinel")
		}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			g, repo := gitFixture(t)
			write(t, repo.Root, "a.txt", "a")
			runGit(t, repo.Root, "add", "a.txt")
			runGit(t, repo.Root, "commit", "-m", "initial")
			request := Request{Repository: repo.Token, Root: repo.Root, Scope: tc.scope}
			baseline, code := g.watch(t.Context(), request)
			if code != "" {
				t.Fatal(code)
			}
			request.After = baseline.(hostGitWatchResult).After
			tc.act(t, repo.Root)
			seen := pollUntil(t, g, request, tc.want)
			if tc.unwanted != "" && seen[tc.unwanted] {
				t.Fatalf("%s woke the watch: %v", tc.unwanted, seen)
			}
		})
	}
}

// git switch, worktree add --detach and worktree remove here write no ref, so only the other
// checkout's own files can tell this one to reload its branches.
func TestHostGitWatchReportsOtherCheckoutsFromRealGit(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name          string
		watchesLinked bool
		act           func(t *testing.T, main, linked string)
	}{
		{"main switches", true, func(t *testing.T, main, _ string) { runGit(t, main, "switch", "spare") }},
		{"linked switches", false, func(t *testing.T, _, linked string) { runGit(t, linked, "switch", "spare") }},
		{"worktree added", false, func(t *testing.T, main, linked string) {
			runGit(t, main, "worktree", "add", "--detach", linked+"-second")
		}},
		{"worktree removed", false, func(t *testing.T, main, linked string) { runGit(t, main, "worktree", "remove", linked) }},
	} {
		for _, scope := range []string{watchScopeAll, watchScopeMetadata} {
			t.Run(tc.name+" "+scope, func(t *testing.T) {
				t.Parallel()
				g, repo := gitFixture(t)
				runGit(t, repo.Root, "commit", "--allow-empty", "-m", "initial")
				runGit(t, repo.Root, "branch", "spare")
				linked := filepath.Join(t.TempDir(), "linked")
				runGit(t, repo.Root, "worktree", "add", "-b", "linked", linked)
				watched := repo
				if tc.watchesLinked {
					watched = bindRepository(t, g, linked)
				}
				request := Request{Repository: watched.Token, Root: watched.Root, Scope: scope}
				baseline, code := g.watch(t.Context(), request)
				if code != "" {
					t.Fatal(code)
				}
				request.After = baseline.(hostGitWatchResult).After
				tc.act(t, repo.Root, linked)
				if seen := pollUntil(t, g, request, "config"); seen["head"] {
					t.Fatalf("another checkout is not this one's head: %v", seen)
				}
			})
		}
	}
}
