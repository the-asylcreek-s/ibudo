//go:build darwin && cgo

package remotefs

import (
	"slices"
	"testing"

	"ibudo-remote/fsevents"
)

func TestMapIndexEvents(t *testing.T) {
	t.Parallel()
	const root = "/work/project"
	const (
		file    = fsevents.FlagItemModified
		created = fsevents.FlagItemCreated | fsevents.FlagItemIsDir
	)
	cases := []struct {
		name       string
		event      fsevents.WatchEvent
		exclusions []string
		want       IndexChanges
		rebuild    bool
	}{
		{name: "a modified file", event: fsevents.WatchEvent{Flags: file, Path: root + "/src/a.go"}, want: IndexChanges{Reconcile: []string{"src/a.go"}}},
		{name: "a created file", event: fsevents.WatchEvent{Flags: fsevents.FlagItemCreated, Path: root + "/a.go"}, want: IndexChanges{Reconcile: []string{"a.go"}}},
		{name: "a created directory", event: fsevents.WatchEvent{Flags: created, Path: root + "/src/new"}, want: IndexChanges{Rescan: []string{"src/new"}}},
		{name: "a renamed directory", event: fsevents.WatchEvent{Flags: fsevents.FlagItemRenamed | fsevents.FlagItemIsDir, Path: root + "/old"}, want: IndexChanges{Rescan: []string{"old"}}},
		{name: "a directory whose permissions changed", event: fsevents.WatchEvent{Flags: fsevents.FlagItemInodeMeta | fsevents.FlagItemIsDir, Path: root + "/src"}, want: IndexChanges{Reconcile: []string{"src"}, Reread: []string{"src"}}},
		{name: "the top .gitignore", event: fsevents.WatchEvent{Flags: file, Path: root + "/.gitignore"}, want: IndexChanges{Rescan: []string{""}}},
		{name: "a nested .gitignore", event: fsevents.WatchEvent{Flags: fsevents.FlagItemCreated, Path: root + "/pkg/inner/.gitignore"}, want: IndexChanges{Rescan: []string{"pkg/inner"}}},
		{name: "a .gitignore in a hidden folder", event: fsevents.WatchEvent{Flags: file, Path: root + "/.cache/.gitignore"}},
		{name: "a repository appears", event: fsevents.WatchEvent{Flags: created, Path: root + "/tool/.git"}, want: IndexChanges{Rescan: []string{"tool"}}},
		{name: "a .git file removed", event: fsevents.WatchEvent{Flags: fsevents.FlagItemRemoved, Path: root + "/wt/.git"}, want: IndexChanges{Rescan: []string{"wt"}}},
		{name: "the .git folder touched", event: fsevents.WatchEvent{Flags: fsevents.FlagItemInodeMeta | fsevents.FlagItemIsDir, Path: root + "/.git"}},
		{name: "git internals", event: fsevents.WatchEvent{Flags: file, Path: root + "/.git/HEAD"}},
		{name: "info/exclude", event: fsevents.WatchEvent{Flags: file, Path: root + "/.git/info/exclude"}, rebuild: true},
		{name: "a nested repository's info/exclude", event: fsevents.WatchEvent{Flags: file, Path: root + "/tool/.git/info/exclude"}, rebuild: true},
		{name: "a hidden file", event: fsevents.WatchEvent{Flags: file, Path: root + "/.env"}},
		{name: "inside a hidden folder", event: fsevents.WatchEvent{Flags: file, Path: root + "/src/.hidden/x"}},
		{name: "a name off the list", event: fsevents.WatchEvent{Flags: file, Path: root + "/dist/a.js"}, want: IndexChanges{Reconcile: []string{"dist/a.js"}}},
		{name: "noise", event: fsevents.WatchEvent{Flags: file, Path: root + "/node_modules/p/index.js"}},
		{name: "the root itself", event: fsevents.WatchEvent{Flags: fsevents.FlagItemInodeMeta | fsevents.FlagItemIsDir, Path: root}},
		{name: "outside the root", event: fsevents.WatchEvent{Flags: file, Path: "/work/project-other/a"}},
		{name: "an excluded directory", event: fsevents.WatchEvent{Flags: file, Path: root + "/state/trace.ndjson"}, exclusions: []string{root + "/state"}},
		{name: "a dropped event", event: fsevents.WatchEvent{Flags: fsevents.FlagMustScanSubDirs, Path: root + "/src"}, rebuild: true},
		{name: "an unmount", event: fsevents.WatchEvent{Flags: fsevents.FlagUnmount, Path: root}, rebuild: true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got, rebuild := MapFSEvents([]fsevents.WatchEvent{c.event}, root, c.exclusions, testNoise)
			if rebuild != c.rebuild || !slices.Equal(got.Reconcile, c.want.Reconcile) || !slices.Equal(got.Rescan, c.want.Rescan) || !slices.Equal(got.Reread, c.want.Reread) {
				t.Fatalf("got %+v rebuild=%v, want %+v rebuild=%v", got, rebuild, c.want, c.rebuild)
			}
		})
	}
}

func TestMapIndexEventsAtTheFilesystemRoot(t *testing.T) {
	t.Parallel()
	got, _ := MapFSEvents([]fsevents.WatchEvent{{Flags: fsevents.FlagItemModified, Path: "/a.txt"}}, "/", nil, nil)
	if !slices.Equal(got.Reconcile, []string{"a.txt"}) {
		t.Fatalf("got %+v", got)
	}
}
