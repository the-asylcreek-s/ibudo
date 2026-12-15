//go:build darwin && cgo

package fsevents

import (
	"fmt"
	"slices"
	"testing"
)

const (
	created  = FlagItemCreated
	removed  = FlagItemRemoved
	modified = FlagItemModified
	isDir    = FlagItemIsDir
)

func TestChangedDirectories(t *testing.T) {
	t.Parallel()
	many := make([]WatchEvent, 0, maxWatchDirectories+1)
	for i := range maxWatchDirectories + 1 {
		many = append(many, WatchEvent{Flags: created, Path: fmt.Sprintf("/r/d%d/f", i)})
	}
	tests := []struct {
		name        string
		events      []WatchEvent
		want        []string
		invalidated []string
		rescan      bool
	}{
		{"nothing", nil, []string{}, nil, false},
		{"file created reloads its parent", []WatchEvent{{Flags: created, Path: "/r/a/f"}}, []string{"a"}, nil, false},
		{"file removed", []WatchEvent{{Flags: removed, Path: "/r/a/f"}}, []string{"a"}, nil, false},
		{"file renamed", []WatchEvent{{Flags: FlagItemRenamed, Path: "/r/a/f"}}, []string{"a"}, nil, false},
		{"file cloned", []WatchEvent{{Flags: FlagItemCloned, Path: "/r/a/f"}}, []string{"a"}, nil, false},
		{"file modified reloads its parent", []WatchEvent{{Flags: modified, Path: "/r/a/f"}}, []string{"a"}, nil, false},
		{"entry in the root", []WatchEvent{{Flags: created, Path: "/r/f"}}, []string{"."}, nil, false},
		{
			"directory created reloads parent and invalidates itself",
			[]WatchEvent{{Flags: created | isDir, Path: "/r/a/d"}}, []string{"a", "a/d"}, []string{"a/d"}, false,
		},
		{
			"directory removed invalidates itself",
			[]WatchEvent{{Flags: removed | isDir, Path: "/r/d"}}, []string{".", "d"}, []string{"d"}, false,
		},
		{"directory modified alone is not a listing change", []WatchEvent{{Flags: modified | isDir, Path: "/r/d"}}, []string{}, nil, false},
		{"directory permissions reload that directory", []WatchEvent{{Flags: FlagItemInodeMeta | isDir, Path: "/r/d"}}, []string{"d"}, nil, false},
		{"directory owner change reloads that directory", []WatchEvent{{Flags: FlagItemChangeOwner | isDir, Path: "/r/d"}}, []string{"d"}, nil, false},
		{"file permissions change nothing listed", []WatchEvent{{Flags: FlagItemInodeMeta, Path: "/r/d/f"}}, []string{}, nil, false},
		{"hardlink modified rescans", []WatchEvent{{Flags: modified | FlagItemIsHardlink, Path: "/r/a/f"}}, nil, nil, true},
		{"hardlink created lists its parent", []WatchEvent{{Flags: created | FlagItemIsHardlink, Path: "/r/a/f"}}, []string{"a"}, nil, false},
		{"poison flag rescans", []WatchEvent{{Flags: created, Path: "/r/a"}, {Flags: FlagMustScanSubDirs, Path: "/r"}}, nil, nil, true},
		{"path without a separator rescans", []WatchEvent{{Flags: created, Path: "f"}}, nil, nil, true},
		{"parent outside the root rescans", []WatchEvent{{Flags: created | isDir, Path: "/r"}}, nil, nil, true},
		{"a sibling of the root rescans", []WatchEvent{{Flags: created, Path: "/other/f"}}, nil, nil, true},
		{
			"directories repeat once and keep log order",
			[]WatchEvent{{Flags: created, Path: "/r/b/f"}, {Flags: created, Path: "/r/a/f"}, {Flags: removed, Path: "/r/b/g"}},
			[]string{"b", "a"}, nil, false,
		},
		{
			"a later directory event invalidates an already listed directory",
			[]WatchEvent{{Flags: created, Path: "/r/a/f"}, {Flags: created | isDir, Path: "/r/a"}},
			[]string{"a", "."}, []string{"a"}, false,
		},
		{"the 64th directory is listed", many[:maxWatchDirectories], nil, nil, false},
		{"the 65th directory rescans", many, nil, nil, true},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			t.Parallel()
			got, invalidated, rescan := changedDirectories("/r", test.events)
			if rescan != test.rescan {
				t.Fatalf("rescan = %v, got %v %v", rescan, got, invalidated)
			}
			if test.rescan {
				if got != nil || invalidated != nil {
					t.Fatalf("a rescan lists %v %v", got, invalidated)
				}
				return
			}
			if test.want != nil && !slices.Equal(got, test.want) {
				t.Fatalf("directories = %v, want %v", got, test.want)
			}
			if got == nil || !slices.Equal(invalidated, test.invalidated) {
				t.Fatalf("directories = %v, invalidated = %v, want %v", got, invalidated, test.invalidated)
			}
		})
	}
}

func TestImplicates(t *testing.T) {
	t.Parallel()
	tests := []struct {
		path, target string
		want         bool
	}{
		{"/a/b", "/a/b", true},
		{"/a", "/a/b", true},
		{"/a/b", "/a/b/c", true},
		{"/a/b", "/a/bc", false},
		{"/a/b/c", "/a/b", false},
		{"/x", "/a/b", false},
		{"/a/b", "", false},
	}
	for _, test := range tests {
		if got := implicates(test.path, test.target); got != test.want {
			t.Errorf("implicates(%q, %q) = %v", test.path, test.target, got)
		}
	}
}

func TestViewFilters(t *testing.T) {
	t.Parallel()
	log := newEventLog(100, 1<<20)
	for i, path := range []string{"/r/a/f", "/r/state/db", "/r/b/f", "/r/a", "/r/state"} {
		log.add(WatchEvent{ID: uint64(i + 1), Flags: created, Path: path})
	}
	tests := []struct {
		name  string
		v     View
		after uint64
		want  []uint64
	}{
		{"empty target matches all", View{Events: true}, 0, []uint64{1, 2, 3, 4, 5}},
		{"only events after the cursor", View{Events: true}, 3, []uint64{4, 5}},
		{"target matches itself and its ancestors", View{Events: true, Target: "/r/a/f"}, 0, []uint64{1, 4}},
		{"the alias matches too", View{Events: true, Target: "/r/b/f", Alias: "/r/a/f"}, 0, []uint64{1, 3, 4}},
		{"exclusions drop the directory and what is under it", View{Events: true, Collect: true, Root: "/r", Exclusions: []string{"/r/state"}}, 0, []uint64{1, 3, 4}},
		{"exclusions are for collecting views", View{Events: true, Exclusions: []string{"/r/state"}}, 0, []uint64{1, 2, 3, 4, 5}},
	}
	for _, test := range tests {
		result := log.read(test.v, test.after)
		var got []uint64
		for _, event := range result.Events {
			got = append(got, event.ID)
		}
		if !slices.Equal(got, test.want) || result.Changed != (len(test.want) > 0) || result.After != 5 {
			t.Errorf("%s: events %v changed=%v after=%d, want %v", test.name, got, result.Changed, result.After, test.want)
		}
	}
	// A reader that only wants to know stops at the first match without collecting.
	if result := log.read(View{}, 4); !result.Changed || result.Events != nil || result.Directories != nil {
		t.Fatalf("revision-only read: %+v", result)
	}
	if result := log.read(View{}, 5); result.Changed {
		t.Fatalf("nothing after the head: %+v", result)
	}
	// A collecting view with nothing to report is an empty list, not a rescan.
	if result := log.read(View{Collect: true, Root: "/r", Exclusions: []string{"/r"}}, 0); result.Changed || result.Rescan || result.Directories == nil || len(result.Directories) != 0 {
		t.Fatalf("excluded root: %+v", result)
	}
}

func TestEventLogOverflowByEntries(t *testing.T) {
	t.Parallel()
	log := newEventLog(3, 1<<20)
	for id := uint64(1); id <= 5; id++ {
		log.add(WatchEvent{ID: id, Flags: modified, Path: "/r/f"})
	}
	if len(log.entries) != 3 || log.evicted != 2 {
		t.Fatalf("entries = %d, evicted = %d", len(log.entries), log.evicted)
	}
	if result := log.read(View{}, 1); !result.Rescan || !result.Changed || result.After != 5 {
		t.Fatalf("a position below the oldest entry kept missed events: %+v", result)
	}
	// At the oldest entry's predecessor every later event is still held.
	if result := log.read(View{}, 2); result.Rescan || !result.Changed {
		t.Fatalf("a position at the evicted count: %+v", result)
	}
	if result := log.read(View{}, 4); result.Rescan || !result.Changed {
		t.Fatalf("a position above the evicted count: %+v", result)
	}
}

func TestEventLogOverflowByBytes(t *testing.T) {
	t.Parallel()
	log := newEventLog(100, 10)
	log.add(WatchEvent{ID: 1, Flags: modified, Path: "/r/aaaa"}) // 7 bytes
	log.add(WatchEvent{ID: 2, Flags: modified, Path: "/r/bbbb"}) // 14 bytes: evicts 1
	if len(log.entries) != 1 || log.evicted != 1 || log.bytes != 7 {
		t.Fatalf("entries = %d, evicted = %d, bytes = %d", len(log.entries), log.evicted, log.bytes)
	}
	if result := log.read(View{}, 0); !result.Rescan {
		t.Fatalf("position 0 is below the evicted count: %+v", result)
	}
	if result := log.read(View{}, 1); result.Rescan || !result.Changed {
		t.Fatalf("position at the evicted count: %+v", result)
	}
}

func TestEventLogPoisonIsStickyAndRoot(t *testing.T) {
	t.Parallel()
	for _, flag := range []uint32{FlagMustScanSubDirs, FlagUserDropped, FlagKernelDropped, FlagEventIDsWrapped, FlagRootChanged, FlagMount, FlagUnmount} {
		log := newEventLog(10, 1<<10)
		log.add(WatchEvent{ID: 0, Flags: flag, Path: "/r"})
		if len(log.entries) != 0 {
			t.Fatalf("flag %#x: an id 0 event was stored", flag)
		}
		result := log.read(View{Collect: true, Root: "/r"}, 9)
		if !result.Rescan || !result.Changed || result.Directories != nil || result.After != 0 {
			t.Fatalf("flag %#x: %+v", flag, result)
		}
		log.add(WatchEvent{ID: 12, Flags: created, Path: "/r/f"})
		if result := log.read(View{}, 12); !result.Rescan {
			t.Fatalf("flag %#x: poison did not stick: %+v", flag, result)
		}
	}
	log := newEventLog(10, 1<<10)
	log.poison()
	if result := log.read(View{}, 0); !result.Rescan || result.After != 0 {
		t.Fatalf("overflowed batch: %+v", result)
	}
}

// FSEvents ids arrive out of order and repeat; a reader by position still sees every event.
func TestEventLogReadsByArrivalOrderWhateverTheIDs(t *testing.T) {
	t.Parallel()
	log := newEventLog(10, 1<<10)
	log.add(WatchEvent{ID: 900, Flags: created, Path: "/r/a"})
	first := log.read(View{Events: true}, 0)
	// Lower than an id already read, and the same as one.
	log.add(WatchEvent{ID: 40, Flags: created, Path: "/r/b"})
	log.add(WatchEvent{ID: 900, Flags: created, Path: "/r/c"})
	second := log.read(View{Events: true}, first.After)
	if len(first.Events) != 1 || len(second.Events) != 2 || second.Events[0].Path != "/r/b" || second.Events[1].Path != "/r/c" {
		t.Fatalf("first %v, second %v", first.Events, second.Events)
	}
	if result := log.read(View{}, second.After); result.Changed || result.After != 3 {
		t.Fatalf("nothing new: %+v", result)
	}
	if result := log.read(View{}, 20); result.Changed || result.After != 3 {
		t.Fatalf("a position ahead of the log: %+v", result)
	}
}
