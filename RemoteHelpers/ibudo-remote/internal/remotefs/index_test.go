package remotefs

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

type indexFixture struct {
	t       *testing.T
	root    string
	options IndexOptions
	index   *Index
}

// newIndexFixture builds an index of an empty temp directory whose global excludes are its own
// (missing) file, so nothing in the owner's $HOME leaks in.
func newIndexFixture(t *testing.T, options IndexOptions) *indexFixture {
	t.Helper()
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	options.GlobalExcludes = filepath.Join(t.TempDir(), "global-ignore")
	return &indexFixture{t: t, root: root, options: options}
}

func (f *indexFixture) write(rel, content string) {
	f.t.Helper()
	path := filepath.Join(f.root, rel)
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		f.t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		f.t.Fatal(err)
	}
}

func (f *indexFixture) mkdir(rel string) {
	f.t.Helper()
	if err := os.MkdirAll(filepath.Join(f.root, rel), 0o700); err != nil {
		f.t.Fatal(err)
	}
}

func (f *indexFixture) remove(rel string) {
	f.t.Helper()
	if err := os.RemoveAll(filepath.Join(f.root, rel)); err != nil {
		f.t.Fatal(err)
	}
}

func (f *indexFixture) build() *Index {
	f.t.Helper()
	index, code := NewIndex(f.root, f.options)
	if code != "" {
		f.t.Fatal(code)
	}
	if err := index.Build(context.Background()); err != nil {
		f.t.Fatal(err)
	}
	f.index = index
	return index
}

func (f *indexFixture) apply(changes IndexChanges) {
	f.t.Helper()
	f.index.Apply(context.Background(), changes)
}

// fresh is what a new scan finds now.
func (f *indexFixture) fresh() map[string]IndexRecord {
	f.t.Helper()
	index, code := NewIndex(f.root, f.options)
	if code != "" {
		f.t.Fatal(code)
	}
	if err := index.Build(context.Background()); err != nil {
		f.t.Fatal(err)
	}
	return recordMap(index.Snapshot().Records)
}

// assertConverged checks the index, and a client that follows it by deltas, against a fresh scan.
func (f *indexFixture) assertConverged(replica *indexReplica) {
	f.t.Helper()
	want := f.fresh()
	assertSameRecords(f.t, "index", recordMap(f.index.Snapshot().Records), want)
	if replica != nil {
		replica.sync(f.index)
		assertSameRecords(f.t, "replica", replica.records, want)
	}
}

func recordMap(records []IndexRecord) map[string]IndexRecord {
	result := make(map[string]IndexRecord, len(records))
	for _, record := range records {
		result[record.Path] = record
	}
	return result
}

// assertSameRecords compares paths and kinds, and size and date of files. A directory's own date
// and size are not kept current between rescans: nothing reports them.
func assertSameRecords(t *testing.T, name string, got, want map[string]IndexRecord) {
	t.Helper()
	var problems []string
	for path, expected := range want {
		actual, ok := got[path]
		switch {
		case !ok:
			problems = append(problems, "missing "+path)
		case actual.Kind != expected.Kind:
			problems = append(problems, fmt.Sprintf("%s is %s, want %s", path, actual.Kind, expected.Kind))
		case expected.Kind == "file" && actual != expected:
			problems = append(problems, fmt.Sprintf("%s is %+v, want %+v", path, actual, expected))
		}
	}
	for path := range got {
		if _, ok := want[path]; !ok {
			problems = append(problems, "extra "+path)
		}
	}
	if len(problems) > 0 {
		slices.Sort(problems)
		if len(problems) > 20 {
			problems = append(problems[:20], fmt.Sprintf("… %d in all", len(problems)))
		}
		t.Fatalf("%s differs from a fresh scan:\n%s", name, strings.Join(problems, "\n"))
	}
}

// indexReplica is a client: one snapshot, then deltas.
type indexReplica struct {
	generation string
	cursor     uint64
	records    map[string]IndexRecord
	resets     int
}

func (r *indexReplica) sync(index *Index) {
	delta, _ := index.Since(r.cursor)
	if r.records == nil || delta.Generation != r.generation || delta.Reset {
		if r.records != nil {
			r.resets++
		}
		snapshot := index.Snapshot()
		r.generation, r.cursor, r.records = snapshot.Generation, snapshot.Cursor, recordMap(snapshot.Records)
		return
	}
	for _, path := range delta.Removes {
		delete(r.records, path)
	}
	for _, record := range delta.Upserts {
		r.records[record.Path] = record
	}
	r.cursor = delta.Cursor
}

func paths(index *Index) []string {
	var result []string
	for _, record := range index.Snapshot().Records {
		result = append(result, record.Path)
	}
	slices.Sort(result)
	return result
}

func TestIndexMatchesLocalSearch(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.write(".gitignore", "*.log\n/build-out\n!keep.log\n")
	f.mkdir(".git")
	f.write("a.go", "x")
	f.write("keep.log", "x")
	f.write("drop.log", "x")
	f.write("build-out/o.txt", "x")
	f.write("src/deep/er/file.go", "x")
	f.write("src/.hidden/x", "x")
	f.write("node_modules/p/index.js", "x")
	f.write("vendor/v.go", "x")
	f.write("nested/.git/HEAD", "x")
	f.write("nested/.gitignore", "*.go\n")
	f.write("nested/skip.go", "x")
	f.write("nested/ok.txt", "x")
	f.write("sub/.gitignore", "inner\n")
	f.write("sub/inner/x", "x")
	f.write("sub/keep", "x")
	outside := t.TempDir()
	if err := os.Symlink(outside, filepath.Join(f.root, "escape")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("a.go", filepath.Join(f.root, "link.go")); err != nil {
		t.Fatal(err)
	}
	f.build()

	scan, code := localSearch(context.Background(), f.root, 50000, 32, 5000, loadIgnoreSet(f.options.GlobalExcludes))
	if code != "" {
		t.Fatal(code)
	}
	want := map[string]IndexRecord{}
	for _, record := range scan.Records {
		relative, _ := filepath.Rel(f.root, record.Path)
		want[relative] = IndexRecord{Path: relative, Kind: record.Kind, Size: record.Size, Modified: record.Modified}
	}
	assertSameRecords(t, "index", recordMap(f.index.Snapshot().Records), want)
	for _, excluded := range []string{"escape", "drop.log", "build-out", "node_modules", "src/.hidden"} {
		if _, ok := want[excluded]; ok {
			t.Fatalf("the fixture should leave %s out", excluded)
		}
	}
	if _, ok := want["link.go"]; !ok || len(want) < 10 {
		t.Fatalf("fixture too thin: %v", want)
	}
}

func TestIndexSingleFileChangesReachAReplicaAsDeltas(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.write("a/one.txt", "1")
	f.write("b/two.txt", "2")
	f.build()
	replica := &indexReplica{}
	f.assertConverged(replica)

	f.write("a/new.txt", "n")
	f.apply(IndexChanges{Reconcile: []string{"a/new.txt"}})
	delta, _ := f.index.Since(replica.cursor)
	if delta.Reset || len(delta.Upserts) != 1 || delta.Upserts[0].Path != "a/new.txt" || len(delta.Removes) != 0 {
		t.Fatalf("a created file should be one upsert, got %+v", delta)
	}
	f.assertConverged(replica)

	f.write("a/one.txt", "longer content")
	f.apply(IndexChanges{Reconcile: []string{"a/one.txt"}})
	f.assertConverged(replica)
	if got := replica.records["a/one.txt"].Size; got != int64(len("longer content")) {
		t.Fatalf("modified file size %d", got)
	}

	f.remove("b/two.txt")
	f.apply(IndexChanges{Reconcile: []string{"b/two.txt"}})
	delta, _ = f.index.Since(replica.cursor)
	if len(delta.Removes) != 1 || delta.Removes[0] != "b/two.txt" {
		t.Fatalf("a removed file should be one removal, got %+v", delta)
	}
	f.assertConverged(replica)

	// The same report twice, and a report for something that did not change, publish nothing.
	cursor := replica.cursor
	f.apply(IndexChanges{Reconcile: []string{"a/new.txt", "a/new.txt", "a/one.txt"}})
	if delta, _ := f.index.Since(cursor); delta.Cursor != cursor || len(delta.Upserts)+len(delta.Removes) != 0 {
		t.Fatalf("a repeated report changed the index: %+v", delta)
	}
	if replica.resets != 0 {
		t.Fatalf("replica reset %d times", replica.resets)
	}
}

func TestIndexFolderRename(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	for i := 0; i < 1000; i++ {
		f.write(fmt.Sprintf("old/d%d/f%d.txt", i%10, i), "x")
	}
	f.write("keep/k.txt", "x")
	f.build()
	replica := &indexReplica{}
	f.assertConverged(replica)

	if err := os.Rename(filepath.Join(f.root, "old"), filepath.Join(f.root, "renamed")); err != nil {
		t.Fatal(err)
	}
	f.apply(IndexChanges{Rescan: []string{"old", "renamed"}})
	f.assertConverged(replica)
	if replica.resets != 0 {
		t.Fatal("a rename of 1k files should still be a delta")
	}
	if _, ok := replica.records["old"]; ok {
		t.Fatal("old directory remained")
	}
	if _, ok := replica.records["renamed/d3/f3.txt"]; !ok {
		t.Fatal("renamed contents missing")
	}

	// Moving it under a directory that did not exist reports the new parent too.
	f.mkdir("deep/er")
	if err := os.Rename(filepath.Join(f.root, "renamed"), filepath.Join(f.root, "deep/er/renamed")); err != nil {
		t.Fatal(err)
	}
	f.apply(IndexChanges{Rescan: []string{"renamed", "deep", "deep/er", "deep/er/renamed"}})
	f.assertConverged(replica)
}

func TestIndexGitignoreEdits(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.mkdir(".git")
	for _, rel := range []string{"a.log", "a.txt", "pkg/b.log", "pkg/b.txt", "pkg/inner/c.log", "pkg/inner/c.txt"} {
		f.write(rel, "x")
	}
	f.build()
	replica := &indexReplica{}
	f.assertConverged(replica)

	steps := []struct {
		name   string
		edit   func()
		rescan string
	}{
		{"ignore logs at the top", func() { f.write(".gitignore", "*.log\n") }, ""},
		{"a nested file re-includes one", func() { f.write("pkg/.gitignore", "!b.log\n") }, "pkg"},
		{"a nested file ignores a directory", func() { f.write("pkg/.gitignore", "inner/\n") }, "pkg"},
		{"the top file goes", func() { f.remove(".gitignore") }, ""},
		{"the nested file goes", func() { f.remove("pkg/.gitignore") }, "pkg"},
	}
	for _, step := range steps {
		step.edit()
		f.apply(IndexChanges{Rescan: []string{step.rescan}})
		f.assertConverged(replica)
		t.Logf("%s: %d records", step.name, len(replica.records))
	}
	if _, ok := replica.records["pkg/inner/c.log"]; !ok {
		t.Fatal("removing the ignore files should bring every file back")
	}

	// A change to the file that matters must change the result, or the test proves nothing.
	f.write(".gitignore", "*.txt\n")
	f.apply(IndexChanges{Rescan: []string{""}})
	f.assertConverged(replica)
	if _, ok := replica.records["a.txt"]; ok {
		t.Fatal("a.txt should be ignored")
	}
}

func TestIndexNestedRepositoryStartsItsOwnRules(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.mkdir(".git")
	f.write(".gitignore", "*.tmp\n")
	f.write("tool/a.tmp", "x")
	f.write("tool/a.go", "x")
	f.build()
	replica := &indexReplica{}
	f.assertConverged(replica)
	if _, ok := replica.records["tool/a.tmp"]; ok {
		t.Fatal("a.tmp should be ignored by the outer repository")
	}

	f.mkdir("tool/.git")
	f.apply(IndexChanges{Rescan: []string{"tool"}}) // what the watch reports for a created .git
	f.assertConverged(replica)
	if _, ok := replica.records["tool/a.tmp"]; !ok {
		t.Fatal("a nested repository does not inherit the outer rules")
	}

	f.remove("tool/.git")
	f.apply(IndexChanges{Rescan: []string{"tool"}})
	f.assertConverged(replica)
	if _, ok := replica.records["tool/a.tmp"]; ok {
		t.Fatal("without its own .git the outer rules apply again")
	}
}

var (
	gitOnce sync.Once
	gitPath string
)

// realGit is resolved once: /usr/bin/git is an xcrun launcher that fails under some sandboxes.
func realGit(t *testing.T) string {
	t.Helper()
	gitOnce.Do(func() {
		if out, err := exec.Command("xcrun", "--find", "git").Output(); err == nil {
			gitPath = strings.TrimSpace(string(out))
		}
	})
	if gitPath == "" {
		t.Skip("git is not installed")
	}
	return gitPath
}

func runGit(t *testing.T, dir string, args ...string) {
	t.Helper()
	command := exec.Command(realGit(t), args...)
	command.Dir = dir
	command.Env = []string{"PATH=/usr/bin:/bin", "HOME=" + t.TempDir(), "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_SYSTEM=/dev/null",
		"GIT_AUTHOR_NAME=t", "GIT_AUTHOR_EMAIL=t@example.com", "GIT_COMMITTER_NAME=t", "GIT_COMMITTER_EMAIL=t@example.com"}
	if out, err := command.CombinedOutput(); err != nil {
		t.Fatalf("git %v: %v\n%s", args, err, out)
	}
}

// A linked worktree has a .git file, not a directory. The index treats it as the scan does.
func TestIndexLinkedWorktree(t *testing.T) {
	t.Parallel()
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	main := filepath.Join(base, "main")
	if err := os.Mkdir(main, 0o700); err != nil {
		t.Fatal(err)
	}
	runGit(t, main, "init", "-q", "-b", "main")
	if err := os.WriteFile(filepath.Join(main, "tracked.txt"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(main, ".gitignore"), []byte("*.out\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	runGit(t, main, "add", ".")
	runGit(t, main, "commit", "-q", "-m", "init")
	worktree := filepath.Join(base, "wt")
	runGit(t, main, "worktree", "add", "-q", worktree)
	if info, err := os.Lstat(filepath.Join(worktree, ".git")); err != nil || info.IsDir() {
		t.Fatalf("expected a .git file in the linked worktree: %v", err)
	}

	f := &indexFixture{t: t, root: worktree, options: IndexOptions{GlobalExcludes: filepath.Join(base, "none")}}
	f.build()
	replica := &indexReplica{}
	f.assertConverged(replica)

	f.write("new.txt", "x")
	f.write("build.out", "x")
	f.write("sub/inside.txt", "x")
	f.apply(IndexChanges{Reconcile: []string{"new.txt", "build.out", "sub/inside.txt"}, Rescan: []string{"sub"}})
	f.assertConverged(replica)
	if _, ok := replica.records["build.out"]; ok {
		t.Fatal("the worktree's .gitignore applies")
	}
	// The events a checkout produces: the .git file itself and files inside the work tree.
	f.apply(IndexChanges{Rescan: []string{""}})
	f.assertConverged(replica)
}

func TestIndexCheckoutStormResetsReplicas(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.write("keep.txt", "x")
	f.build()
	replica := &indexReplica{}
	f.assertConverged(replica)

	var changed []string
	for i := 0; i < MaxIndexDelta+500; i++ {
		rel := fmt.Sprintf("branch/d%d/f%d.txt", i%20, i)
		f.write(rel, "x")
		changed = append(changed, rel)
	}
	f.apply(IndexChanges{Reconcile: changed, Rescan: []string{"branch"}})
	f.assertConverged(replica)
	if replica.resets != 1 {
		t.Fatalf("a storm bigger than one delta should reset the replica once, got %d", replica.resets)
	}
	// The replica caught up from a fresh snapshot and is on deltas again.
	f.write("after.txt", "x")
	f.apply(IndexChanges{Reconcile: []string{"after.txt"}})
	f.assertConverged(replica)
	if replica.resets != 1 {
		t.Fatalf("resets %d", replica.resets)
	}
}

func TestIndexCursorsOutsideTheHistoryReset(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.build()
	snapshot := f.index.Snapshot()
	if delta, _ := f.index.Since(snapshot.Cursor + 5); !delta.Reset {
		t.Fatal("a cursor ahead of the index is unknown")
	}
	// Push the early batches out of the ring.
	for round := 0; round < 3; round++ {
		var changed []string
		for i := 0; i < 4000; i++ {
			rel := fmt.Sprintf("r%d/f%d.txt", round, i)
			f.write(rel, "x")
			changed = append(changed, rel)
		}
		f.apply(IndexChanges{Rescan: []string{fmt.Sprintf("r%d", round)}})
	}
	if delta, _ := f.index.Since(snapshot.Cursor); !delta.Reset {
		t.Fatal("a cursor older than the ring should reset")
	}
	latest := f.index.Snapshot()
	if delta, _ := f.index.Since(latest.Cursor); delta.Reset || len(delta.Upserts) != 0 {
		t.Fatalf("an up to date cursor should wait, got %+v", delta)
	}
}

func TestIndexSinceWakesOnPublish(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.build()
	delta, wake := f.index.Since(f.index.Snapshot().Cursor)
	if delta.Reset {
		t.Fatal("unexpected reset")
	}
	select {
	case <-wake:
		t.Fatal("woke with nothing published")
	default:
	}
	f.write("a.txt", "x")
	f.apply(IndexChanges{Reconcile: []string{"a.txt"}})
	select {
	case <-wake:
	case <-time.After(time.Second):
		t.Fatal("no wake after a publish")
	}
}

func TestIndexRebuildPublishesTheDifference(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.write("a/one.txt", "1")
	f.write("b/two.txt", "2")
	f.build()
	replica := &indexReplica{}
	f.assertConverged(replica)

	// Changes nobody reported: the rebuild finds them and keeps the replica's cursor valid.
	f.write("a/three.txt", "3")
	f.remove("b")
	f.write("c/four.txt", "4")
	if err := f.index.Rebuild(context.Background()); err != nil {
		t.Fatal(err)
	}
	f.assertConverged(replica)
	if replica.resets != 0 {
		t.Fatal("a rebuild is a delta, not a new generation")
	}

	// A failed rebuild leaves the last good snapshot serving.
	before := paths(f.index)
	f.remove("")
	if err := f.index.Rebuild(context.Background()); err == nil {
		t.Fatal("rebuilding a vanished root should fail")
	}
	if !slices.Equal(before, paths(f.index)) {
		t.Fatal("a failed rebuild changed the snapshot")
	}
}

func TestIndexCapsReportLimitedCoverage(t *testing.T) {
	t.Parallel()
	t.Run("records", func(t *testing.T) {
		f := newIndexFixture(t, IndexOptions{Limits: IndexLimits{Records: 6, Depth: 32}})
		for _, dir := range []string{"a", "b", "c"} {
			f.write(dir+"/top.txt", "x")
			f.write(dir+"/sub/deep.txt", "x")
		}
		f.build()
		snapshot := f.index.Snapshot()
		if len(snapshot.Records) != 6 || !slices.Equal(snapshot.Limited, []string{"recordCount"}) {
			t.Fatalf("got %d records, limited %v", len(snapshot.Records), snapshot.Limited)
		}
		// Past the cap nothing is added; room freed by a removal is taken.
		f.write("new.txt", "x")
		f.apply(IndexChanges{Reconcile: []string{"new.txt"}})
		if got := len(f.index.Snapshot().Records); got != 6 {
			t.Fatalf("an index at its cap grew to %d", got)
		}
		var victim string
		for _, record := range snapshot.Records {
			if record.Kind == "file" {
				victim = record.Path
				break
			}
		}
		f.remove(victim)
		f.write("newer.txt", "x")
		f.apply(IndexChanges{Reconcile: []string{victim, "newer.txt"}})
		found := recordMap(f.index.Snapshot().Records)
		if _, gone := found[victim]; gone || len(found) != 6 {
			t.Fatalf("removal then add: %d records, %s still there: %v", len(found), victim, gone)
		}
		if _, ok := found["newer.txt"]; !ok {
			t.Fatal("freed room was not taken")
		}
	})
	t.Run("a directory the scan never reached", func(t *testing.T) {
		f := newIndexFixture(t, IndexOptions{Limits: IndexLimits{Records: 3, Depth: 32}})
		f.write("a/x.txt", "x")
		f.write("b/x.txt", "x")
		f.write("c/x.txt", "x")
		f.build()
		var unscanned string
		for _, name := range []string{"a", "b", "c"} {
			if f.index.lookup(name).scanned == false {
				unscanned = name
			}
		}
		if unscanned == "" {
			t.Fatal("expected a directory the cap left unscanned")
		}
		f.write(unscanned+"/late.txt", "x")
		f.apply(IndexChanges{Reconcile: []string{unscanned + "/late.txt"}})
		if _, ok := recordMap(f.index.Snapshot().Records)[unscanned+"/late.txt"]; ok {
			t.Fatal("an event under an unscanned directory should be dropped")
		}
	})
	t.Run("depth", func(t *testing.T) {
		f := newIndexFixture(t, IndexOptions{Limits: IndexLimits{Records: 100, Depth: 2}})
		f.write("a/b/ok.txt", "x")
		f.write("a/b/c/too-deep.txt", "x")
		f.build()
		if got := f.index.Snapshot().Limited; !slices.Equal(got, []string{"depth"}) {
			t.Fatalf("limited %v", got)
		}
		f.write("a/b/c/also.txt", "x")
		f.apply(IndexChanges{Reconcile: []string{"a/b/c/also.txt"}, Rescan: []string{"a/b/c"}})
		for path := range recordMap(f.index.Snapshot().Records) {
			if strings.Count(path, "/") >= 2 {
				t.Fatalf("%s is past the depth cap", path)
			}
		}
	})
	t.Run("time", func(t *testing.T) {
		f := newIndexFixture(t, IndexOptions{Limits: IndexLimits{Records: 100, Depth: 32, Scan: time.Nanosecond}})
		f.write("a.txt", "x")
		f.build()
		if got := f.index.Snapshot().Limited; !slices.Equal(got, []string{"elapsedTime"}) {
			t.Fatalf("limited %v", got)
		}
	})
}

func TestIndexGlobalExcludesChangeIsDetectedAndRebuilt(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.mkdir(".git")
	f.write("a.tmp", "x")
	f.write("a.txt", "x")
	f.build()
	if f.index.ExcludeFilesChanged() {
		t.Fatal("nothing changed yet")
	}
	if err := os.WriteFile(f.options.GlobalExcludes, []byte("*.tmp\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if !f.index.ExcludeFilesChanged() {
		t.Fatal("the global excludes file changed")
	}
	replica := &indexReplica{}
	replica.sync(f.index)
	if err := f.index.Rebuild(context.Background()); err != nil {
		t.Fatal(err)
	}
	if f.index.ExcludeFilesChanged() {
		t.Fatal("the rebuild read the new file")
	}
	f.assertConverged(replica)
	if _, ok := replica.records["a.tmp"]; ok {
		t.Fatal("a.tmp should be ignored now")
	}
}

func TestIndexIgnoresHiddenAndNoisePaths(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.write("a.txt", "x")
	f.build()
	before := f.index.Snapshot().Cursor
	f.write(".env", "x")
	f.write("node_modules/p/i.js", "x")
	f.write("src/.hidden", "x")
	f.write("src/a.txt", "x")
	f.apply(IndexChanges{Reconcile: []string{".env", "node_modules", "node_modules/p/i.js", "src/.hidden", "build", "src"}})
	if got := paths(f.index); !slices.Equal(got, []string{"a.txt", "src", "src/a.txt"}) {
		t.Fatalf("paths %v", got)
	}
	f.assertConverged(nil)
	_ = before
}

func TestIndexLeavesOutOnlyTheNamesOnItsList(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: []string{"skip"}})
	f.write("node_modules/a.js", "x")
	f.write("skip/b", "x")
	f.build()
	f.write("vendor/c.go", "x")
	f.write("skip/d", "x")
	f.apply(IndexChanges{Reconcile: []string{"skip", "skip/d"}, Rescan: []string{"vendor"}})
	if got := paths(f.index); !slices.Equal(got, []string{"node_modules", "node_modules/a.js", "vendor", "vendor/c.go"}) {
		t.Fatalf("paths %v", got)
	}
}

func TestIndexKindChangeAtOnePath(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.write("thing/inside.txt", "x")
	f.build()
	replica := &indexReplica{}
	f.assertConverged(replica)
	f.remove("thing")
	f.write("thing", "now a file")
	f.apply(IndexChanges{Reconcile: []string{"thing/inside.txt", "thing"}})
	f.assertConverged(replica)
	f.remove("thing")
	f.write("thing/again.txt", "x")
	f.apply(IndexChanges{Reconcile: []string{"thing", "thing/again.txt"}})
	f.assertConverged(replica)
}

func TestIndexSymlinkContainment(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.write("real.txt", "x")
	f.build()
	outside := t.TempDir()
	if err := os.Symlink(outside, filepath.Join(f.root, "out")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("real.txt", filepath.Join(f.root, "in")); err != nil {
		t.Fatal(err)
	}
	f.apply(IndexChanges{Reconcile: []string{"out", "in"}})
	if got := paths(f.index); !slices.Equal(got, []string{"in", "real.txt"}) {
		t.Fatalf("paths %v", got)
	}
	f.assertConverged(nil)
}

func TestNewIndexRefusesAMissingRoot(t *testing.T) {
	t.Parallel()
	if _, code := NewIndex(filepath.Join(t.TempDir(), "missing"), IndexOptions{Noise: testNoise}); code == "" {
		t.Fatal("a missing root should be refused")
	}
}

// The numbers behind the design: one changed file against a full scan, at 100k files.
func indexBenchmarkRoot(b *testing.B, directories, perDirectory int) string {
	b.Helper()
	root, err := filepath.EvalSymlinks(b.TempDir())
	if err != nil {
		b.Fatal(err)
	}
	for d := 0; d < directories; d++ {
		dir := filepath.Join(root, fmt.Sprintf("pkg%04d", d))
		if err := os.MkdirAll(dir, 0o700); err != nil {
			b.Fatal(err)
		}
		for f := 0; f < perDirectory; f++ {
			if err := os.WriteFile(filepath.Join(dir, fmt.Sprintf("file%04d.go", f)), nil, 0o600); err != nil {
				b.Fatal(err)
			}
		}
	}
	return root
}

func benchmarkIndex(b *testing.B, root string) *Index {
	b.Helper()
	index, code := NewIndex(root, IndexOptions{
		Limits:         IndexLimits{Records: 200000, Depth: 32, Scan: time.Minute},
		GlobalExcludes: filepath.Join(b.TempDir(), "none"),
	})
	if code != "" {
		b.Fatal(code)
	}
	return index
}

func BenchmarkIndexBuild100k(b *testing.B) {
	root := indexBenchmarkRoot(b, 1000, 100)
	index := benchmarkIndex(b, root)
	b.ReportAllocs()
	for b.Loop() {
		if err := index.Build(context.Background()); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkIndexRebuild100k(b *testing.B) {
	root := indexBenchmarkRoot(b, 1000, 100)
	index := benchmarkIndex(b, root)
	if err := index.Build(context.Background()); err != nil {
		b.Fatal(err)
	}
	b.ReportAllocs()
	for b.Loop() {
		if err := index.Rebuild(context.Background()); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkIndexSingleFileChange100k(b *testing.B) { benchmarkSingleFileChange(b, false) }

// In a repository, each change also reads the .gitignore files above the entry.
func BenchmarkIndexSingleFileChange100kInRepository(b *testing.B) { benchmarkSingleFileChange(b, true) }

func benchmarkSingleFileChange(b *testing.B, repository bool) {
	root := indexBenchmarkRoot(b, 1000, 100)
	if repository {
		if err := os.Mkdir(filepath.Join(root, ".git"), 0o700); err != nil {
			b.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(root, ".gitignore"), []byte("*.log\n/out\n"), 0o600); err != nil {
			b.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(root, "pkg0500", ".gitignore"), []byte("*.tmp\n"), 0o600); err != nil {
			b.Fatal(err)
		}
	}
	index := benchmarkIndex(b, root)
	if err := index.Build(context.Background()); err != nil {
		b.Fatal(err)
	}
	target := "pkg0500/file0050.go"
	b.ReportAllocs()
	i := 0
	for b.Loop() {
		// A write the watch reports: the stat sees a new size every time.
		if err := os.WriteFile(filepath.Join(root, target), make([]byte, 1+i%7), 0o600); err != nil {
			b.Fatal(err)
		}
		i++
		index.Apply(context.Background(), IndexChanges{Reconcile: []string{target}})
	}
}

func BenchmarkIndexSnapshot100k(b *testing.B) {
	root := indexBenchmarkRoot(b, 1000, 100)
	index := benchmarkIndex(b, root)
	if err := index.Build(context.Background()); err != nil {
		b.Fatal(err)
	}
	b.ReportAllocs()
	for b.Loop() {
		if got := len(index.Snapshot().Records); got != 101000 {
			b.Fatalf("records %d", got)
		}
	}
}

// partlyListed returns a directory the cap cut off mid-listing: some children in, not all.
func partlyListed(t *testing.T, index *Index) (string, *node) {
	t.Helper()
	var found *node
	var foundPath string
	var walk func(rel string, n *node)
	walk = func(rel string, n *node) {
		for name, child := range n.children {
			childRel := joinRelative(rel, name)
			if child.isDir && !child.scanned && len(child.children) > 0 && found == nil {
				found, foundPath = child, childRel
			}
			if child.isDir {
				walk(childRel, child)
			}
		}
	}
	walk("", index.top)
	if found == nil {
		t.Fatal("expected a directory the cap cut off mid-listing")
	}
	return foundPath, found
}

func TestIndexPartlyListedDirectoryStillTakesRemovalsAndUpdates(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Limits: IndexLimits{Records: 3, Depth: 32}})
	for _, name := range []string{"d1", "d2", "d3", "d4"} {
		f.write("p/"+name+"/f.txt", "x")
	}
	f.build()
	dir, node := partlyListed(t, f.index)
	var names []string
	for name := range node.children {
		names = append(names, name)
	}
	slices.Sort(names)

	// A removal under a directory the cap cut off is still a removal.
	gone := joinRelative(dir, names[0])
	f.remove(gone)
	f.apply(IndexChanges{Reconcile: []string{gone}})
	if _, ok := recordMap(f.index.Snapshot().Records)[gone]; ok {
		t.Fatalf("%s was removed from disk but stayed in the index", gone)
	}

	// So is a rename: the old name goes, and the new one is not added to a directory that is not listed.
	if len(names) > 1 {
		old := joinRelative(dir, names[1])
		renamed := joinRelative(dir, "renamed")
		if err := os.Rename(filepath.Join(f.root, old), filepath.Join(f.root, renamed)); err != nil {
			t.Fatal(err)
		}
		f.apply(IndexChanges{Rescan: []string{old, renamed}})
		records := recordMap(f.index.Snapshot().Records)
		if _, ok := records[old]; ok {
			t.Fatalf("%s was renamed away but stayed in the index", old)
		}
		if _, ok := records[renamed]; ok {
			t.Fatalf("%s was added to a directory that is only partly listed", renamed)
		}
	}
}

func TestIndexCaseOnlyRename(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.write("a.txt", "x")
	f.write("Foo/inside.txt", "x")
	f.build()
	replica := &indexReplica{}
	f.assertConverged(replica)

	if err := os.Rename(filepath.Join(f.root, "a.txt"), filepath.Join(f.root, "tmp.txt")); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(filepath.Join(f.root, "tmp.txt"), filepath.Join(f.root, "A.txt")); err != nil {
		t.Fatal(err)
	}
	// The watch reports both names, in either order.
	f.apply(IndexChanges{Reconcile: []string{"A.txt", "a.txt"}})
	f.assertConverged(replica)
	if err := os.Rename(filepath.Join(f.root, "A.txt"), filepath.Join(f.root, "tmp.txt")); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(filepath.Join(f.root, "tmp.txt"), filepath.Join(f.root, "a.txt")); err != nil {
		t.Fatal(err)
	}
	f.apply(IndexChanges{Reconcile: []string{"a.txt", "A.txt"}})
	f.assertConverged(replica)

	if err := os.Rename(filepath.Join(f.root, "Foo"), filepath.Join(f.root, "tmp")); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(filepath.Join(f.root, "tmp"), filepath.Join(f.root, "foo")); err != nil {
		t.Fatal(err)
	}
	f.apply(IndexChanges{Rescan: []string{"Foo", "foo"}})
	f.assertConverged(replica)
}

func TestIndexDirectoryUnreadableWhenCreated(t *testing.T) {
	t.Parallel()
	if os.Geteuid() == 0 {
		t.Skip("root reads every directory")
	}
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.write("keep.txt", "x")
	f.build()
	replica := &indexReplica{}
	f.assertConverged(replica)

	f.write("d/inside.txt", "x")
	if err := os.Chmod(filepath.Join(f.root, "d"), 0); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(filepath.Join(f.root, "d"), 0o700) })
	f.apply(IndexChanges{Rescan: []string{"d"}}) // created while unreadable
	if _, ok := recordMap(f.index.Snapshot().Records)["d/inside.txt"]; ok {
		t.Fatal("an unreadable directory should list nothing")
	}
	if err := os.Chmod(filepath.Join(f.root, "d"), 0o755); err != nil {
		t.Fatal(err)
	}
	f.apply(IndexChanges{Reconcile: []string{"d"}, Reread: []string{"d"}}) // the permission change is all the watch reports
	f.assertConverged(replica)
	if _, ok := replica.records["d/inside.txt"]; !ok {
		t.Fatal("the directory's contents never appeared")
	}
}

func TestIndexRecordCapReasonClearsOnceARebuildFillsTheRoom(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Limits: IndexLimits{Records: 10, Depth: 32}})
	for i := 0; i < 15; i++ {
		f.write(fmt.Sprintf("f%02d.txt", i), "x")
	}
	f.build()
	if got := f.index.Snapshot().Limited; !slices.Equal(got, []string{"recordCount"}) || f.index.RefillNeeded() {
		t.Fatalf("limited %v, refill %v", got, f.index.RefillNeeded())
	}
	// Deleting files does not make the index complete: the ones the cap turned away are missing.
	for i := 0; i < 15; i++ {
		rel := fmt.Sprintf("f%02d.txt", i)
		if _, kept := recordMap(f.index.Snapshot().Records)[rel]; kept {
			f.remove(rel)
			f.apply(IndexChanges{Reconcile: []string{rel}})
		}
	}
	if !f.index.RefillNeeded() {
		t.Fatalf("an index with room again, after being cut off, should ask for a rebuild: %d records", len(f.index.Snapshot().Records))
	}
	if err := f.index.Rebuild(context.Background()); err != nil {
		t.Fatal(err)
	}
	snapshot := f.index.Snapshot()
	if len(snapshot.Records) != 5 || len(snapshot.Limited) != 0 || f.index.RefillNeeded() {
		t.Fatalf("after the rebuild: %d records, limited %v", len(snapshot.Records), snapshot.Limited)
	}
}

// A directory listing cached earlier in a batch must not hide a file created after it was read.
func TestIndexCaseCheckReadsAgainBeforeDenyingAFile(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.write("d/a.txt", "x")
	f.build()
	if _, err := os.Lstat(filepath.Join(f.root, "d", "A.TXT")); err != nil {
		t.Skip("the volume tells names apart by case")
	}
	cache := newApplyCache(IndexChanges{})
	cache.names["d"] = map[string]bool{"a.txt": true} // read before b.txt existed
	f.write("d/b.txt", "x")
	info, err := os.Lstat(filepath.Join(f.root, "d", "b.txt"))
	if err != nil {
		t.Fatal(err)
	}
	cache.batchFolded["d/b.txt"] = 2 // as if the batch also named D/B.txt
	if f.index.spelledOtherwise("d/b.txt", "d", f.index.lookup("d"), info, cache) {
		t.Fatal("a file created after the cached listing was refused")
	}
}

// The directory listing is only worth reading when a differently cased sibling is known.
func TestIndexCaseCheckSkipsTheListingWithoutACasedSibling(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.write("d/a.txt", "x")
	f.build()
	f.write("d/b.txt", "x")
	info, err := os.Lstat(filepath.Join(f.root, "d", "b.txt"))
	if err != nil {
		t.Fatal(err)
	}
	cache := newApplyCache(IndexChanges{Reconcile: []string{"d/b.txt"}})
	if f.index.spelledOtherwise("d/b.txt", "d", f.index.lookup("d"), info, cache) || len(cache.names) != 0 {
		t.Fatalf("a file with no cased sibling read the listing: %v", cache.names)
	}
}

// A watch that reports only the directory that changed (kqueue-style) makes the index look at the
// directory's names: what is new on the disk, and what is gone, with nothing below it read again.
func TestIndexRelistReconcilesTheNamesOfAChangedDirectory(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.write("src/keep.go", "x")
	f.write("src/gone.go", "x")
	f.write("src/deep/inner.go", "x")
	index := f.build()
	replica := &indexReplica{}
	f.assertConverged(replica)

	f.write("src/new.go", "x")
	f.write("src/newdir/inside.go", "x")
	f.write("src/.hidden", "x")
	f.write("src/node_modules/noise.js", "x")
	f.remove("src/gone.go")
	f.apply(IndexChanges{Relist: []string{"src", "missing", "src/keep.go"}})
	f.assertConverged(replica)
	if replica.resets != 0 {
		t.Fatalf("a relist is a delta, not a reset: %d", replica.resets)
	}
	got := paths(index)
	for _, want := range []string{"src/new.go", "src/newdir", "src/newdir/inside.go"} {
		if !slices.Contains(got, want) {
			t.Errorf("%s missing from %q", want, got)
		}
	}
	if slices.Contains(got, "src/gone.go") {
		t.Errorf("src/gone.go should be gone: %q", got)
	}
}

// The directory hook runs before each listing, for the first scan and for a subtree read later, and
// never for a directory the index does not cover.
func TestIndexDirectoryHookRunsBeforeEachListing(t *testing.T) {
	t.Parallel()
	f := newIndexFixture(t, IndexOptions{Noise: testNoise})
	f.write("a/b/file.txt", "x")
	f.write("node_modules/p/x.js", "x")
	f.write(".hidden/y/z.txt", "x")
	f.write("ignored/x", "x")
	f.write(".gitignore", "/ignored\n")
	f.mkdir(".git")
	var mu sync.Mutex
	var heard []string
	index, code := NewIndex(f.root, f.options)
	if code != "" {
		t.Fatal(code)
	}
	index.SetDirectoryHook(func(rel string) {
		mu.Lock()
		defer mu.Unlock()
		heard = append(heard, rel)
	})
	f.index = index
	if err := index.Build(context.Background()); err != nil {
		t.Fatal(err)
	}
	slices.Sort(heard)
	if want := []string{"", "a", "a/b"}; !slices.Equal(heard, want) {
		t.Fatalf("heard %q, want %q", heard, want)
	}
	heard = nil
	f.write("a/c/d/new.txt", "x")
	f.apply(IndexChanges{Rescan: []string{"a/c"}})
	slices.Sort(heard)
	if want := []string{"a/c", "a/c/d"}; !slices.Equal(heard, want) {
		t.Fatalf("after a new directory: heard %q, want %q", heard, want)
	}
}

// Git reads info/exclude from the common git directory: a linked worktree shares the main
// checkout's, and a submodule has its own. Both have a .git file, not a directory.
func TestIndexReadsExcludesBehindADotGitFile(t *testing.T) {
	t.Parallel()
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	f := &indexFixture{t: t, root: base, options: IndexOptions{GlobalExcludes: filepath.Join(base, "none")}}
	for _, repository := range []string{"main", "library"} {
		f.mkdir(repository)
		runGit(t, filepath.Join(base, repository), "init", "-q", "-b", "main")
		runGit(t, filepath.Join(base, repository), "commit", "-q", "--allow-empty", "-m", "init")
	}
	main := filepath.Join(base, "main")
	runGit(t, main, "-c", "protocol.file.allow=always", "submodule", "add", "-q", filepath.Join(base, "library"), "sub")
	runGit(t, main, "worktree", "add", "-q", filepath.Join(base, "wt"))
	runGit(t, main, "worktree", "add", "-q", "--relative-paths", filepath.Join(base, "relative"))
	f.write("main/.git/info/exclude", "shared.local\n")
	f.write("main/.git/modules/sub/info/exclude", "sub.local\n")
	for _, name := range []string{"wt/shared.local", "wt/nested/shared.local", "relative/shared.local", "main/sub/sub.local", "main/sub/shared.local"} {
		f.write(name, "x")
	}

	listed := func(root string) []string {
		index := (&indexFixture{t: t, root: filepath.Join(base, root), options: f.options}).build()
		var files []string
		for _, record := range index.Snapshot().Records {
			if strings.HasSuffix(record.Path, ".local") {
				files = append(files, record.Path)
			}
		}
		slices.Sort(files)
		return files
	}
	for root, want := range map[string][]string{
		"wt":        nil,
		"wt/nested": nil,
		"relative":  nil,
		"main/sub":  {"shared.local"},
		// A submodule met during the scan of its superproject keeps its own excludes.
		"main": {"sub/shared.local"},
	} {
		if got := listed(root); !slices.Equal(got, want) {
			t.Errorf("%s lists %v, want %v", root, got, want)
		}
	}
}

func TestIndexIgnoresABrokenDotGitFile(t *testing.T) {
	t.Parallel()
	for name, content := range map[string]string{
		"missing directory": "gitdir: /nonexistent/ibudo\n",
		"no prefix":         "not a git file\n",
		"no path":           "gitdir: \n",
		"huge":              "gitdir: " + strings.Repeat("a/", 1<<20),
		"nul":               "gitdir: \x00\n",
	} {
		f := newIndexFixture(t, IndexOptions{Noise: testNoise})
		f.write(".git", content)
		f.write("info/exclude", "kept.txt\n")
		f.write("kept.txt", "x")
		f.build()
		if _, ok := recordMap(f.index.Snapshot().Records)["kept.txt"]; !ok {
			t.Errorf("%s: kept.txt is hidden", name)
		}
	}
}

// A linked worktree's exclude file is outside its root, so no event reports a change to it.
func TestIndexLinkedWorktreeExcludeChangeIsDetected(t *testing.T) {
	t.Parallel()
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	main, worktree := filepath.Join(base, "main"), filepath.Join(base, "wt")
	if err := os.Mkdir(main, 0o700); err != nil {
		t.Fatal(err)
	}
	runGit(t, main, "init", "-q", "-b", "main")
	runGit(t, main, "commit", "-q", "--allow-empty", "-m", "init")
	runGit(t, main, "worktree", "add", "-q", worktree)
	f := &indexFixture{t: t, root: worktree, options: IndexOptions{GlobalExcludes: filepath.Join(base, "none")}}
	f.write("a.tmp", "x")
	f.build()
	if f.index.ExcludeFilesChanged() {
		t.Fatal("nothing changed yet")
	}
	if err := os.WriteFile(filepath.Join(main, ".git", "info", "exclude"), []byte("*.tmp\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if !f.index.ExcludeFilesChanged() {
		t.Fatal("the shared exclude file changed")
	}
	if err := f.index.Rebuild(context.Background()); err != nil {
		t.Fatal(err)
	}
	if _, ok := recordMap(f.index.Snapshot().Records)["a.tmp"]; ok || f.index.ExcludeFilesChanged() {
		t.Fatal("the rebuild read the new file")
	}
}
