package git

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"sync"
	"testing"
	"time"

	"ibudo-remote/gitrepository"
)

// fakeRemoteWatch stands in for a helper's fs.watch: it answers what the test queued for a root and
// records the roots and cursors it was asked about. A poll the caller ends answers "cancelled", as the
// owner's sshFilesChannel does (TestSSHGitRemoteWatchReportsAPollTheCallerEndedAsCancelled).
type fakeRemoteWatch struct {
	mu      sync.Mutex
	calls   []remoteCall
	answers map[string][]RemoteChanges
	code    string
	hold    chan struct{} // when set, an answer waits for it
}

type remoteCall struct {
	root  string
	after uint64
	noise []string
}

func (f *fakeRemoteWatch) watch(ctx context.Context, root string, after uint64, noise []string) (RemoteChanges, string) {
	f.mu.Lock()
	f.calls = append(f.calls, remoteCall{root, after, noise})
	code, hold := f.code, f.hold
	var answer RemoteChanges
	quiet := false
	switch queue := f.answers[root]; {
	case len(queue) > 0:
		answer, f.answers[root] = queue[0], queue[1:]
	case after == 0:
		answer = RemoteChanges{After: 1 << 40, Watching: true}
	default:
		quiet = true
	}
	f.mu.Unlock()
	if quiet && code == "" { // a long poll with nothing to say waits for the caller to give up
		<-ctx.Done()
		return RemoteChanges{}, "cancelled"
	}
	if hold != nil {
		select {
		case <-hold:
		case <-ctx.Done():
			return RemoteChanges{}, "cancelled"
		}
	}
	if code != "" {
		return RemoteChanges{}, code
	}
	return answer, ""
}

func (f *fakeRemoteWatch) callsFor(root string) []remoteCall {
	f.mu.Lock()
	defer f.mu.Unlock()
	var calls []remoteCall
	for _, call := range f.calls {
		if call.root == root {
			calls = append(calls, call)
		}
	}
	return calls
}

// countingExecutor counts the git processes a service starts.
type countingExecutor struct {
	Executor
	mu    sync.Mutex
	runs  int
	other int
}

func (c *countingExecutor) Execute(ctx context.Context, request gitrepository.Request, input *os.File, emit func(gitrepository.Event) error) gitrepository.Result {
	c.mu.Lock()
	if request.Method == "git.run" {
		c.runs++
	} else {
		c.other++
	}
	c.mu.Unlock()
	return c.Executor.Execute(ctx, request, input, emit)
}

func (c *countingExecutor) gitRuns() int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.runs
}

func remoteFixture(t *testing.T) (*Service, gitrepository.Repository, *fakeRemoteWatch, *countingExecutor) {
	t.Helper()
	g, repo := gitFixture(t)
	counting := &countingExecutor{Executor: g.Executor}
	g.Executor = counting
	fake := &fakeRemoteWatch{answers: map[string][]RemoteChanges{}}
	g.RemoteWatch = fake.watch
	return g, repo, fake, counting
}

func watchOnce(t *testing.T, g *Service, repo gitrepository.Repository, after []uint64) hostGitWatchResult {
	t.Helper()
	reply, code := g.watch(context.Background(), Request{Repository: repo.Token, Root: repo.Root, After: after})
	if code != "" {
		t.Fatalf("watch: %s", code)
	}
	return reply.(hostGitWatchResult)
}

func TestRemoteGitWatchBaselineAsksTheHelperForACursorAndSignalsNothing(t *testing.T) {
	t.Parallel()
	g, repo, fake, _ := remoteFixture(t)
	fake.answers[repo.Root] = []RemoteChanges{{After: 1<<40 + 3, Watching: true}}
	reply, code := g.watch(context.Background(), Request{Repository: repo.Token, Root: repo.Root, Noise: []string{"skip"}})
	if code != "" {
		t.Fatalf("watch: %s", code)
	}
	result := reply.(hostGitWatchResult)
	if result.Changed || result.DroppedDetail || len(result.Roles) != 0 || !slices.Equal(result.After, []uint64{1<<40 + 3}) || result.Watching != nil {
		t.Fatalf("result %+v", result)
	}
	if calls := fake.callsFor(repo.Root); len(calls) != 1 || calls[0].after != 0 || !slices.Equal(calls[0].noise, []string{"skip"}) {
		t.Fatalf("the baseline asks with cursor 0 and the request's noise: %+v", calls)
	}
}

func TestRemoteGitWatchMetadataScopeAsksTheHelperOnlyForTheGitDirectory(t *testing.T) {
	t.Parallel()
	g, repo, fake, _ := remoteFixture(t)
	request := Request{Repository: repo.Token, Root: repo.Root, Scope: watchScopeMetadata, Noise: []string{"build"}}
	if _, code := g.watch(context.Background(), request); code != "" {
		t.Fatalf("watch: %s", code)
	}
	if calls := fake.callsFor(repo.Root); len(calls) != 0 {
		t.Fatalf("a metadata watch leaves the working tree alone: %+v", calls)
	}
	calls := fake.callsFor(filepath.Join(repo.Root, ".git"))
	if len(calls) != 1 {
		t.Fatalf("a metadata watch asks for the git directory: %+v", fake.calls)
	}
	if calls[0].noise != nil {
		t.Fatalf("a branch called build/x is not noise: %+v", calls)
	}
}

func TestRemoteGitWatchClassifiesTheHelpersPathsIntoRoles(t *testing.T) {
	t.Parallel()
	g, repo, fake, _ := remoteFixture(t)
	cursor := uint64(1<<40 + 3)
	fake.answers[repo.Root] = []RemoteChanges{
		{After: cursor, Watching: true},
		{After: cursor + 5, Changed: true, Watching: true, Paths: []string{
			".git/HEAD", ".git/index", ".git/refs/heads/main", ".git/packed-refs", ".git/config", ".git/logs/refs/stash",
			".git/index.lock", ".git/objects/ab", "src/a.go", ".github/ci.yml",
		}},
	}
	baseline := watchOnce(t, g, repo, nil)
	result := watchOnce(t, g, repo, baseline.After)
	want := []string{"config", "head", "index", "packedRefs", "refs", "stash", "workingTree"}
	if !result.Changed || result.DroppedDetail || !slices.Equal(result.Roles, want) || !slices.Equal(result.After, []uint64{cursor + 5}) {
		t.Fatalf("result %+v, want roles %v", result, want)
	}
	if wantPaths := []string{".github/ci.yml", "src/a.go"}; !slices.Equal(result.Paths, wantPaths) {
		t.Fatalf("paths %v, want %v", result.Paths, wantPaths)
	}
	if calls := fake.callsFor(repo.Root); len(calls) != 2 || calls[1].after != cursor {
		t.Fatalf("the poll continues from the baseline cursor: %+v", calls)
	}
}

func TestRemoteGitWatchRescanDropsDetailAndRestartsTheCursor(t *testing.T) {
	t.Parallel()
	g, repo, fake, _ := remoteFixture(t)
	fake.answers[repo.Root] = []RemoteChanges{
		{After: 1<<40 + 1, Watching: true},
		{After: 0, Changed: true, Rescan: true, Watching: true},
	}
	baseline := watchOnce(t, g, repo, nil)
	result := watchOnce(t, g, repo, baseline.After)
	if !result.Changed || !result.DroppedDetail || !slices.Equal(result.After, []uint64{0}) {
		t.Fatalf("result %+v", result)
	}
}

func TestRemoteGitWatchSaysNotWatchingWhenTheHelperCannotOrDoesNotKnowHow(t *testing.T) {
	t.Parallel()
	for name, answer := range map[string]struct {
		changes RemoteChanges
		code    string
	}{
		"a watch that is off":     {changes: RemoteChanges{Watching: false}},
		"a helper without the op": {code: "unsupported_method"},
	} {
		g, repo, fake, _ := remoteFixture(t)
		fake.code = answer.code
		fake.answers[repo.Root] = []RemoteChanges{answer.changes}
		result := watchOnce(t, g, repo, nil)
		if result.Watching == nil || *result.Watching || result.Changed || len(result.Roles) != 0 {
			t.Errorf("%s: %+v", name, result)
		}
	}
}

func TestRemoteGitWatchReportsOtherHelperErrors(t *testing.T) {
	t.Parallel()
	g, repo, fake, _ := remoteFixture(t)
	fake.code = "stale_session"
	if _, code := g.watch(context.Background(), Request{Repository: repo.Token, Root: repo.Root}); code != "stale_session" {
		t.Fatalf("code %q", code)
	}
}

func TestRemoteGitWatchCanBeCancelled(t *testing.T) {
	t.Parallel()
	g, repo, fake, _ := remoteFixture(t)
	fake.hold = make(chan struct{})
	ctx, cancel := context.WithCancel(context.Background())
	go func() {
		defer cancel()
		for deadline := time.Now().Add(10 * time.Second); len(fake.callsFor(repo.Root)) == 0 && time.Now().Before(deadline); {
			time.Sleep(2 * time.Millisecond)
		}
	}()
	if _, code := g.watch(ctx, Request{Repository: repo.Token, Root: repo.Root}); code != "cancelled" {
		t.Fatalf("code %q", code)
	}
}

func TestRemoteGitWatchRemembersTheLayoutBriefly(t *testing.T) {
	t.Parallel()
	g, repo, _, counting := remoteFixture(t)
	g.RemoteLayoutTTL = time.Hour
	for range 3 {
		watchOnce(t, g, repo, nil)
	}
	if runs := counting.gitRuns(); runs != 1 {
		t.Fatalf("git ran %d times for three polls", runs)
	}
	g.RemoteLayoutTTL = time.Nanosecond
	g.layouts.entries = nil
	watchOnce(t, g, repo, nil)
	before := counting.gitRuns()
	time.Sleep(2 * time.Millisecond)
	watchOnce(t, g, repo, nil)
	if counting.gitRuns() <= before {
		t.Fatal("an expired layout is asked of git again")
	}
}

func TestRemoteGitWatchReadsTheLayoutFromGitAloneForALinkedWorktree(t *testing.T) {
	t.Parallel()
	g, repo, fake, _ := remoteFixture(t)
	if output, err := exec.Command("git", "-C", repo.Root, "-c", "user.name=Test", "-c", "user.email=test@example.com",
		"commit", "--allow-empty", "-m", "initial").CombinedOutput(); err != nil {
		t.Fatalf("commit: %s %v", output, err)
	}
	worktree := filepath.Join(t.TempDir(), "linked")
	if output, err := exec.Command("git", "-C", repo.Root, "worktree", "add", "-b", "linked", worktree).CombinedOutput(); err != nil {
		t.Fatalf("worktree add: %s %v", output, err)
	}
	worktree, _ = filepath.EvalSymlinks(worktree)
	linked := bindRepository(t, g, worktree)
	gitDir := filepath.Join(repo.Root, ".git", "worktrees", "linked")
	common := filepath.Join(repo.Root, ".git")
	layout, code := g.watchLayout(context.Background(), linked.Token, linked.Root, watchScopeAll)
	if code != "" || layout.classifier.gitDir != gitDir || layout.classifier.commonDir != common {
		t.Fatalf("layout %+v (%s)", layout.classifier, code)
	}
	// A linked worktree keeps both outside its root, and the git directory sits inside the common one.
	if !slices.Equal(layout.roots, []string{linked.Root, common}) {
		t.Fatalf("roots %v", layout.roots)
	}
	fake.answers[linked.Root] = []RemoteChanges{{After: 1<<40 + 1, Watching: true}}
	fake.answers[common] = []RemoteChanges{{After: 2<<40 + 1, Watching: true}}
	baseline := watchOnce(t, g, linked, nil)
	if !slices.Equal(baseline.After, []uint64{1<<40 + 1, 2<<40 + 1}) {
		t.Fatalf("one cursor per root: %+v", baseline)
	}
	fake.answers[common] = []RemoteChanges{{After: 2<<40 + 2, Changed: true, Watching: true, Paths: []string{"worktrees/linked/HEAD"}}}
	result := watchOnce(t, g, linked, baseline.After)
	if !result.Changed || !slices.Equal(result.Roles, []string{"head"}) {
		t.Fatalf("a linked worktree's HEAD change is seen through the common directory: %+v", result)
	}
	fake.answers[common] = []RemoteChanges{{After: 2<<40 + 3, Changed: true, Watching: true, Paths: []string{"HEAD"}}}
	result = watchOnce(t, g, linked, result.After)
	if !result.Changed || !slices.Equal(result.Roles, []string{"config"}) {
		t.Fatalf("the main checkout switching reloads the branches: %+v", result)
	}
}

// A bare repository's directory is not called .git, so its helper cannot tell a branch called build/x
// from a build folder. It still needs the list when the working tree is inside that directory.
func TestRemoteGitWatchSendsABareRepositoryTheNoiseOnlyWhenItHoldsTheWorkingTree(t *testing.T) {
	t.Parallel()
	g, repo, fake, _ := remoteFixture(t)
	parent, _ := filepath.EvalSymlinks(t.TempDir())
	bare := filepath.Join(parent, "proj.git")
	outside, inside := filepath.Join(parent, "outside"), filepath.Join(bare, "inside")
	for _, args := range [][]string{
		{"-C", repo.Root, "-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "initial"},
		{"clone", "--bare", repo.Root, bare},
		{"-C", bare, "worktree", "add", "-b", "build/x", outside},
		{"-C", bare, "worktree", "add", "-b", "build/y", inside},
	} {
		if output, err := exec.Command("git", args...).CombinedOutput(); err != nil {
			t.Fatalf("git %v: %s %v", args, output, err)
		}
	}
	noise := []string{"build"}
	for _, test := range []struct {
		worktree string
		want     []string
	}{{outside, nil}, {inside, noise}} {
		linked := bindRepository(t, g, test.worktree)
		for _, scope := range []string{watchScopeAll, watchScopeMetadata} {
			if _, code := g.watch(context.Background(), Request{Repository: linked.Token, Root: linked.Root, Scope: scope, Noise: noise}); code != "" {
				t.Fatalf("watch %s: %s", scope, code)
			}
			calls := fake.callsFor(bare)
			if len(calls) == 0 || !slices.Equal(calls[len(calls)-1].noise, test.want) {
				t.Fatalf("%s, scope %s: want noise %v for the bare repository: %+v", test.worktree, scope, test.want, calls)
			}
		}
		if calls := fake.callsFor(linked.Root); len(calls) != 1 || !slices.Equal(calls[0].noise, noise) {
			t.Fatalf("the working tree leaves the noise out: %+v", calls)
		}
	}
}

// The helper's reply to a quiet poll arrives after its own 20 s, and git.watch's bound ends the poll
// before that: the caller gets "no change", not an error, so the client simply asks again.
func TestRemoteGitWatchQuietPollPastTheBoundIsNoChange(t *testing.T) {
	t.Parallel()
	g, repo, _, _ := remoteFixture(t)
	g.pollBound = 30 * time.Millisecond
	baseline := watchOnce(t, g, repo, nil)
	result := watchOnce(t, g, repo, baseline.After)
	if result.Changed || len(result.Roles) != 0 || !slices.Equal(result.After, baseline.After) {
		t.Fatalf("a quiet poll: %+v, want no change at %v", result, baseline.After)
	}
}

// With two roots, the one that wakes ends the poll of the other; the other's "cancelled" must not
// replace the change that was found.
func TestRemoteGitWatchChangeInOneRootSurvivesTheOthersCancelledPoll(t *testing.T) {
	t.Parallel()
	g, repo, fake, _ := remoteFixture(t)
	worktree := filepath.Join(t.TempDir(), "linked")
	if output, err := exec.Command("git", "-C", repo.Root, "-c", "user.name=Test", "-c", "user.email=test@example.com",
		"commit", "--allow-empty", "-m", "initial").CombinedOutput(); err != nil {
		t.Fatalf("commit: %s %v", output, err)
	}
	if output, err := exec.Command("git", "-C", repo.Root, "worktree", "add", "-b", "linked", worktree).CombinedOutput(); err != nil {
		t.Fatalf("worktree add: %s %v", output, err)
	}
	worktree, _ = filepath.EvalSymlinks(worktree)
	linked := bindRepository(t, g, worktree)
	common := filepath.Join(repo.Root, ".git")
	fake.answers[linked.Root] = []RemoteChanges{{After: 1<<40 + 1, Watching: true}}
	fake.answers[common] = []RemoteChanges{{After: 2<<40 + 1, Watching: true}}
	baseline := watchOnce(t, g, linked, nil)

	fake.answers[common] = []RemoteChanges{{After: 2<<40 + 2, Changed: true, Watching: true, Paths: []string{"refs/heads/topic/x"}}}
	result := watchOnce(t, g, linked, baseline.After)
	if !result.Changed || !slices.Equal(result.Roles, []string{"refs"}) || !slices.Equal(result.After, []uint64{1<<40 + 1, 2<<40 + 2}) {
		t.Fatalf("result %+v: the quiet root keeps its cursor, the other's change is reported", result)
	}
}

func TestRemoteGitWatchNamesOnlyWhatItCanName(t *testing.T) {
	t.Parallel()
	overCap := make([]string, 0, maxWatchPaths+1)
	for i := range maxWatchPaths + 1 {
		overCap = append(overCap, "dir/file"+strconv.Itoa(i))
	}
	tests := []struct {
		name      string
		answer    RemoteChanges
		wantPaths []string
		dropped   bool
	}{
		{"rename names both paths", RemoteChanges{Paths: []string{"old.go", "new.go"}}, []string{"new.go", "old.go"}, false},
		{"duplicates are named once", RemoteChanges{Paths: []string{"a.go", "a.go"}}, []string{"a.go"}, false},
		{"the root itself is anything", RemoteChanges{Paths: []string{"a.go", ""}}, nil, false},
		{"over the cap is anything", RemoteChanges{Paths: overCap}, nil, false},
		{"a rescan drops detail", RemoteChanges{Rescan: true}, nil, true},
		{"git metadata alone names nothing", RemoteChanges{Paths: []string{".git/HEAD"}}, nil, false},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			t.Parallel()
			g, repo, fake, _ := remoteFixture(t)
			test.answer.After, test.answer.Changed, test.answer.Watching = 1<<40+2, true, true
			fake.answers[repo.Root] = []RemoteChanges{{After: 1<<40 + 1, Watching: true}, test.answer}
			baseline := watchOnce(t, g, repo, nil)
			result := watchOnce(t, g, repo, baseline.After)
			if !slices.Equal(result.Paths, test.wantPaths) || result.DroppedDetail != test.dropped {
				t.Fatalf("paths %v dropped %v, want %v %v", result.Paths, result.DroppedDetail, test.wantPaths, test.dropped)
			}
			if test.name != "a rescan drops detail" && test.name != "git metadata alone names nothing" && !slices.Contains(result.Roles, "workingTree") {
				t.Fatalf("workingTree must stay in the roles: %v", result.Roles)
			}
		})
	}
}
