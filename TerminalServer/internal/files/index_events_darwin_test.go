package files

import (
	"slices"
	"testing"

	"ibudo-remote/filesystem"
)

func TestMapIndexEvents(t *testing.T) {
	t.Parallel()
	const root = "/work/project"
	const (
		file    = flagItemModified
		created = flagItemCreated | flagItemIsDir
	)
	cases := []struct {
		name       string
		event      WatchEvent
		exclusions []string
		want       filesystem.IndexChanges
		rebuild    bool
	}{
		{name: "a modified file", event: WatchEvent{Flags: file, Path: root + "/src/a.go"}, want: filesystem.IndexChanges{Reconcile: []string{"src/a.go"}}},
		{name: "a created file", event: WatchEvent{Flags: flagItemCreated, Path: root + "/a.go"}, want: filesystem.IndexChanges{Reconcile: []string{"a.go"}}},
		{name: "a created directory", event: WatchEvent{Flags: created, Path: root + "/src/new"}, want: filesystem.IndexChanges{Rescan: []string{"src/new"}}},
		{name: "a renamed directory", event: WatchEvent{Flags: flagItemRenamed | flagItemIsDir, Path: root + "/old"}, want: filesystem.IndexChanges{Rescan: []string{"old"}}},
		{name: "a directory whose permissions changed", event: WatchEvent{Flags: flagItemInodeMeta | flagItemIsDir, Path: root + "/src"}, want: filesystem.IndexChanges{Reconcile: []string{"src"}, Reread: []string{"src"}}},
		{name: "the top .gitignore", event: WatchEvent{Flags: file, Path: root + "/.gitignore"}, want: filesystem.IndexChanges{Rescan: []string{""}}},
		{name: "a nested .gitignore", event: WatchEvent{Flags: flagItemCreated, Path: root + "/pkg/inner/.gitignore"}, want: filesystem.IndexChanges{Rescan: []string{"pkg/inner"}}},
		{name: "a .gitignore in a hidden folder", event: WatchEvent{Flags: file, Path: root + "/.cache/.gitignore"}},
		{name: "a repository appears", event: WatchEvent{Flags: created, Path: root + "/tool/.git"}, want: filesystem.IndexChanges{Rescan: []string{"tool"}}},
		{name: "a .git file removed", event: WatchEvent{Flags: flagItemRemoved, Path: root + "/wt/.git"}, want: filesystem.IndexChanges{Rescan: []string{"wt"}}},
		{name: "the .git folder touched", event: WatchEvent{Flags: flagItemInodeMeta | flagItemIsDir, Path: root + "/.git"}},
		{name: "git internals", event: WatchEvent{Flags: file, Path: root + "/.git/HEAD"}},
		{name: "info/exclude", event: WatchEvent{Flags: file, Path: root + "/.git/info/exclude"}, rebuild: true},
		{name: "a nested repository's info/exclude", event: WatchEvent{Flags: file, Path: root + "/tool/.git/info/exclude"}, rebuild: true},
		{name: "a hidden file", event: WatchEvent{Flags: file, Path: root + "/.env"}},
		{name: "inside a hidden folder", event: WatchEvent{Flags: file, Path: root + "/src/.hidden/x"}},
		{name: "static noise", event: WatchEvent{Flags: file, Path: root + "/node_modules/p/index.js"}},
		{name: "the root itself", event: WatchEvent{Flags: flagItemInodeMeta | flagItemIsDir, Path: root}},
		{name: "outside the root", event: WatchEvent{Flags: file, Path: "/work/project-other/a"}},
		{name: "an excluded directory", event: WatchEvent{Flags: file, Path: root + "/state/trace.ndjson"}, exclusions: []string{root + "/state"}},
		{name: "a dropped event", event: WatchEvent{Flags: flagMustScanSubDirs, Path: root + "/src"}, rebuild: true},
		{name: "an unmount", event: WatchEvent{Flags: flagUnmount, Path: root}, rebuild: true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got, rebuild := mapIndexEvents([]WatchEvent{c.event}, root, c.exclusions)
			if rebuild != c.rebuild || !slices.Equal(got.Reconcile, c.want.Reconcile) || !slices.Equal(got.Rescan, c.want.Rescan) || !slices.Equal(got.Reread, c.want.Reread) {
				t.Fatalf("got %+v rebuild=%v, want %+v rebuild=%v", got, rebuild, c.want, c.rebuild)
			}
		})
	}
}

func TestMapIndexEventsAtTheFilesystemRoot(t *testing.T) {
	t.Parallel()
	got, _ := mapIndexEvents([]WatchEvent{{Flags: flagItemModified, Path: "/a.txt"}}, "/", nil)
	if !slices.Equal(got.Reconcile, []string{"a.txt"}) {
		t.Fatalf("got %+v", got)
	}
}
