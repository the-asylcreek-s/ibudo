package remotefs

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"testing"
	"time"
)

type serviceFixture struct {
	t       *testing.T
	service *Service
	clock   time.Time
}

func newServiceFixture(t *testing.T) *serviceFixture {
	t.Helper()
	f := &serviceFixture{t: t, clock: time.Unix(1_000_000, 0)}
	f.service = NewService(IndexOptions{GlobalExcludes: filepath.Join(t.TempDir(), "global-ignore")})
	f.service.now = func() time.Time { return f.clock }
	f.service.newNotifier = nil // these tests are about a root that is scanned and refreshed; see service_watch_test.go
	return f
}

func (f *serviceFixture) root(files ...string) string {
	f.t.Helper()
	root, err := filepath.EvalSymlinks(f.t.TempDir())
	if err != nil {
		f.t.Fatal(err)
	}
	for _, name := range files {
		writeSearchFile(f.t, filepath.Join(root, name))
	}
	return root
}

func (f *serviceFixture) call(request map[string]any) ([]byte, string) {
	f.t.Helper()
	payload, err := json.Marshal(request)
	if err != nil {
		f.t.Fatal(err)
	}
	return f.service.Execute(context.Background(), payload)
}

func (f *serviceFixture) open(root string) indexOpened {
	f.t.Helper()
	data, code := f.call(map[string]any{"method": "fs.index.open", "root": root, "noise": testNoise})
	if code != "" {
		f.t.Fatalf("open %s: %s", root, code)
	}
	var opened indexOpened
	if err := json.Unmarshal(data, &opened); err != nil {
		f.t.Fatal(err)
	}
	return opened
}

func (f *serviceFixture) pages(root string, opened indexOpened) []IndexRecord {
	f.t.Helper()
	var records []IndexRecord
	for page := 0; page < opened.Pages; page++ {
		data, code := f.call(map[string]any{"method": "fs.index.page", "root": root, "token": opened.Token, "page": page})
		if code != "" {
			f.t.Fatalf("page %d: %s", page, code)
		}
		var values []IndexRecord
		if err := json.Unmarshal(data, &values); err != nil {
			f.t.Fatal(err)
		}
		records = append(records, values...)
	}
	return records
}

func (f *serviceFixture) refresh(root string, opened indexOpened) indexRefreshed {
	f.t.Helper()
	data, code := f.call(map[string]any{
		"method": "fs.index.refresh", "root": root, "generation": opened.Generation, "cursor": opened.Cursor,
	})
	if code != "" {
		f.t.Fatalf("refresh: %s", code)
	}
	var refreshed indexRefreshed
	if err := json.Unmarshal(data, &refreshed); err != nil {
		f.t.Fatal(err)
	}
	return refreshed
}

func recordPaths(records []IndexRecord) []string {
	paths := []string{}
	for _, record := range records {
		paths = append(paths, record.Path)
	}
	slices.Sort(paths)
	return paths
}

func TestServiceOpenPagesTheSnapshotAndRefreshReturnsTheDelta(t *testing.T) {
	t.Parallel()
	f := newServiceFixture(t)
	root := f.root("a.txt", "src/b.go", "node_modules/skip.js", ".hidden/x")
	opened := f.open(root)
	if opened.Generation == "" || opened.Total != 3 || len(opened.Limited) != 0 {
		t.Fatalf("opened %+v", opened)
	}
	if got := recordPaths(f.pages(root, opened)); !slices.Equal(got, []string{"a.txt", "src", "src/b.go"}) {
		t.Fatalf("snapshot %q", got)
	}

	writeSearchFile(t, filepath.Join(root, "src", "new.go"))
	if err := os.Remove(filepath.Join(root, "a.txt")); err != nil {
		t.Fatal(err)
	}
	refreshed := f.refresh(root, opened)
	if refreshed.Reset || refreshed.Generation != opened.Generation || refreshed.Cursor <= opened.Cursor ||
		!slices.Equal(recordPaths(refreshed.Upserts), []string{"src", "src/new.go"}) || !slices.Equal(refreshed.Removes, []string{"a.txt"}) {
		t.Fatalf("refresh %+v", refreshed)
	}

	// Nothing changed since: an empty delta at the same cursor, never null lists.
	again := f.refresh(root, indexOpened{Generation: opened.Generation, Cursor: refreshed.Cursor})
	if again.Reset || again.Cursor != refreshed.Cursor || again.Upserts == nil || again.Removes == nil || again.Limited == nil ||
		len(again.Upserts)+len(again.Removes) != 0 {
		t.Fatalf("quiet refresh %+v", again)
	}
}

func TestServiceRefreshResetsWhenTheIndexCannotContinue(t *testing.T) {
	t.Parallel()
	f := newServiceFixture(t)
	root := f.root("a.txt")
	opened := f.open(root)

	stale := opened
	stale.Generation = "someone-else"
	if got := f.refresh(root, stale); !got.Reset {
		t.Fatalf("a foreign generation must reset: %+v", got)
	}
	ahead := opened
	ahead.Cursor += 100
	if got := f.refresh(root, ahead); !got.Reset {
		t.Fatalf("a cursor from the future must reset: %+v", got)
	}
	elsewhere := f.root("b.txt")
	if got := f.refresh(elsewhere, opened); !got.Reset {
		t.Fatalf("a root nobody opened must reset: %+v", got)
	}

	f.clock = f.clock.Add(serviceIdleTTL + time.Second)
	if got := f.refresh(root, opened); !got.Reset {
		t.Fatalf("an idle index must have been dropped: %+v", got)
	}
}

func TestServiceKeepsAtMostMaxRootsLeastRecentlyUsedOut(t *testing.T) {
	t.Parallel()
	f := newServiceFixture(t)
	f.service.maxRoots = 2
	roots := []string{f.root("a"), f.root("b"), f.root("c")}
	opened := []indexOpened{f.open(roots[0])}
	f.clock = f.clock.Add(time.Second)
	opened = append(opened, f.open(roots[1]))
	f.clock = f.clock.Add(time.Second)
	f.refresh(roots[0], opened[0]) // the first root is now the more recent
	f.clock = f.clock.Add(time.Second)
	opened = append(opened, f.open(roots[2]))

	if got := f.refresh(roots[1], opened[1]); !got.Reset {
		t.Fatalf("the least recently used root must be out: %+v", got)
	}
	if got := f.refresh(roots[0], opened[0]); got.Reset {
		t.Fatalf("a recently used root must stay: %+v", got)
	}
}

func TestServiceOpenAgainRescansANonWatchedRoot(t *testing.T) {
	t.Parallel()
	f := newServiceFixture(t)
	root := f.root("a.txt")
	first := f.open(root)
	writeSearchFile(t, filepath.Join(root, "later.txt"))
	second := f.open(root)
	if second.Generation != first.Generation {
		t.Fatalf("the index is kept, so its generation must be: %q then %q", first.Generation, second.Generation)
	}
	if got := recordPaths(f.pages(root, second)); !slices.Equal(got, []string{"a.txt", "later.txt"}) {
		t.Fatalf("a reopened index must show the disk: %q", got)
	}
	if got := f.refresh(root, first); got.Reset || !slices.Equal(recordPaths(got.Upserts), []string{"later.txt"}) {
		t.Fatalf("a client on the first cursor still continues: %+v", got)
	}
}

// A home folder is kept like any other root and refreshes as a delta; see service_watch_test.go for its watch.
func TestServiceRefusesTheWholeDiskButKeepsHomeLikeAnyRoot(t *testing.T) {
	t.Parallel()
	f := newServiceFixture(t)
	if _, code := f.call(map[string]any{"method": "fs.index.open", "root": "/"}); code != "too_broad" {
		t.Fatalf("/: %q", code)
	}
	home := f.root("notes.txt")
	opened := f.open(home)
	if opened.Total != 1 || len(f.pages(home, opened)) != 1 {
		t.Fatalf("home opens: %+v", opened)
	}
	if got := f.refresh(home, opened); got.Reset {
		t.Fatalf("home is kept, so a refresh answers a delta: %+v", got)
	}
}

func TestServicePagesAreBoundedAndReleasedAfterTheLast(t *testing.T) {
	t.Parallel()
	f := newServiceFixture(t)
	root := f.root()
	total := servicePageRecords*2 + 5
	for i := 0; i < total; i++ {
		writeSearchFile(t, filepath.Join(root, fmt.Sprintf("d%02d", i%20), fmt.Sprintf("f%05d", i)))
	}
	opened := f.open(root)
	if opened.Total != total+20 || opened.Pages < 3 {
		t.Fatalf("opened %+v", opened)
	}
	for page := 0; page < opened.Pages; page++ {
		data, code := f.call(map[string]any{"method": "fs.index.page", "root": root, "token": opened.Token, "page": page})
		if code != "" || len(data) > servicePageBytes {
			t.Fatalf("page %d: %d bytes, %q", page, len(data), code)
		}
	}
	if _, code := f.call(map[string]any{"method": "fs.index.page", "root": root, "token": opened.Token, "page": 0}); code != "stale_cursor" {
		t.Fatalf("the last page releases the set, got %q", code)
	}
}

func TestServicePageRefusesAForeignRootAnExpiredSetAndOutOfRangePages(t *testing.T) {
	t.Parallel()
	f := newServiceFixture(t)
	root := f.root("a", "b")
	opened := f.open(root)
	for name, request := range map[string]map[string]any{
		"root":  {"method": "fs.index.page", "root": f.root(), "token": opened.Token, "page": 0},
		"page":  {"method": "fs.index.page", "root": root, "token": opened.Token, "page": opened.Pages},
		"token": {"method": "fs.index.page", "root": root, "token": "999", "page": 0},
	} {
		if _, code := f.call(request); code != "stale_cursor" {
			t.Errorf("%s: %q", name, code)
		}
	}
	f.clock = f.clock.Add(pageSetTTL + time.Second)
	if _, code := f.call(map[string]any{"method": "fs.index.page", "root": root, "token": opened.Token, "page": 0}); code != "stale_cursor" {
		t.Fatalf("expired: %q", code)
	}
}

func TestServiceHoldsAtMostMaxPageSets(t *testing.T) {
	t.Parallel()
	f := newServiceFixture(t)
	for i := 0; i < maxPageSets; i++ {
		f.open(f.root("a"))
	}
	if _, code := f.call(map[string]any{"method": "fs.index.open", "root": f.root("a")}); code != "busy" {
		t.Fatalf("a fifth unread snapshot: %q", code)
	}
}

func TestServiceDecodesStrictly(t *testing.T) {
	t.Parallel()
	f := newServiceFixture(t)
	root := f.root("a")
	opened := f.open(root)
	cases := map[string]map[string]any{
		"unknown field":         {"method": "fs.index.open", "root": root, "path": root},
		"open with a token":     {"method": "fs.index.open", "root": root, "token": "1"},
		"page without a token":  {"method": "fs.index.page", "root": root, "page": 0},
		"negative page":         {"method": "fs.index.page", "root": root, "token": opened.Token, "page": -1},
		"refresh no generation": {"method": "fs.index.refresh", "root": root, "cursor": 0},
		"refresh no cursor":     {"method": "fs.index.refresh", "root": root, "generation": opened.Generation},
		"relative root":         {"method": "fs.index.open", "root": "relative"},
		"refresh with noise":    {"method": "fs.index.refresh", "root": root, "generation": opened.Generation, "cursor": 0, "noise": []string{}},
	}
	for name, request := range cases {
		if _, code := f.call(request); code != "invalid_path" {
			t.Errorf("%s: %q", name, code)
		}
	}
	if _, code := f.call(map[string]any{"method": "fs.index.drop", "root": root}); code != "unsupported_method" {
		t.Errorf("unknown index method: %q", code)
	}
	if _, code := f.service.Execute(context.Background(), []byte(`{"method":"fs.index.open","root":"`+root+`"} {}`)); code != "invalid_path" {
		t.Errorf("trailing data: %q", code)
	}
}

func TestServiceOpenReportsAMissingRootAndAFile(t *testing.T) {
	t.Parallel()
	f := newServiceFixture(t)
	root := f.root("file.txt")
	if _, code := f.call(map[string]any{"method": "fs.index.open", "root": filepath.Join(root, "nope")}); code != "not_found" {
		t.Errorf("missing: %q", code)
	}
	if _, code := f.call(map[string]any{"method": "fs.index.open", "root": filepath.Join(root, "file.txt")}); code != "not_directory" {
		t.Errorf("file: %q", code)
	}
	// A failed first scan is not kept: the next open starts over.
	writeSearchFile(t, filepath.Join(root, "other"))
	if opened := f.open(root); opened.Total != 2 {
		t.Fatalf("opened %+v", opened)
	}
}

func TestServiceOtherMethodsAreServedAsBefore(t *testing.T) {
	t.Parallel()
	f := newServiceFixture(t)
	root := f.root("a.txt")
	data, code := f.call(map[string]any{"method": "fs.stat", "root": root, "path": filepath.Join(root, "a.txt")})
	if code != "" {
		t.Fatalf("stat: %q", code)
	}
	var meta Metadata
	if json.Unmarshal(data, &meta) != nil || meta.Kind != "file" {
		t.Fatalf("stat %s", data)
	}
	if _, code := f.call(map[string]any{"method": "fs.search", "root": root, "path": root, "query": "a"}); code == "" {
		t.Fatalf("fs.search must be gone: %q", code)
	}
}

func TestServiceConcurrentOpensOfOneRootShareOneIndex(t *testing.T) {
	t.Parallel()
	f := newServiceFixture(t)
	root := f.root("a.txt", "b/c.txt")
	var wg sync.WaitGroup
	generations := make([]string, 4)
	for i := range generations {
		wg.Add(1)
		go func() {
			defer wg.Done()
			payload, _ := json.Marshal(map[string]any{"method": "fs.index.open", "root": root})
			data, code := f.service.Execute(context.Background(), payload)
			var opened indexOpened
			if code != "" || json.Unmarshal(data, &opened) != nil {
				return
			}
			generations[i] = opened.Generation
		}()
	}
	wg.Wait()
	for _, generation := range generations {
		if generation == "" || generation != generations[0] {
			t.Fatalf("generations %q", generations)
		}
	}
}

func TestServiceOpenRefusesACancelledRequest(t *testing.T) {
	t.Parallel()
	f := newServiceFixture(t)
	root := f.root("a.txt")
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	payload, _ := json.Marshal(map[string]any{"method": "fs.index.open", "root": root})
	if _, code := f.service.Execute(ctx, payload); code != "cancelled" {
		t.Fatalf("cancelled open: %q", code)
	}
	if opened := f.open(root); opened.Total != 1 {
		t.Fatalf("opened %+v", opened)
	}
}
