package server

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	"ibudo-terminal-server/internal/files"
	"ibudo-terminal-server/internal/hostapi"
)

func TestHostFilesIndexOpenReportsContextErrors(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	if err := os.WriteFile(filepath.Join(root, "file.txt"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	owner := hostapi.Identity{ServerID: "owner", Epoch: "epoch"}
	h := &hostServices{identity: owner}
	payload, err := json.Marshal(map[string]any{"root": root})
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []struct {
		err  error
		code string
	}{{context.Canceled, "cancelled"}, {context.DeadlineExceeded, "timeout"}} {
		t.Run(want.code, func(t *testing.T) {
			var ctx context.Context
			var cancel context.CancelFunc
			if want.err == context.Canceled {
				ctx, cancel = context.WithCancel(context.Background())
			} else {
				ctx, cancel = context.WithDeadline(context.Background(), time.Now().Add(-time.Second))
			}
			cancel()
			if ctx.Err() != want.err {
				t.Fatal(ctx.Err())
			}
			reply := h.execute(ctx, hostapi.Request{Version: hostapi.Version, ID: want.code, Identity: &owner, Method: "files.index.open", Payload: payload})
			if reply.Error == nil || reply.Error.Code != want.code {
				t.Errorf("with %v, files.index.open returned %+v, want %s", ctx.Err(), reply.Error, want.code)
			}
		})
	}
}

func TestHostFilesTreeWatchIgnoresSearchFailureTrace(t *testing.T) {
	t.Run("root as created", func(t *testing.T) {
		t.Parallel()
		testTreeWatchIgnoresIbudoWrites(t, func(root string) string { return root })
	})
	// A shell can report its directory in any capitalisation on a case-insensitive volume.
	t.Run("root in another case", func(t *testing.T) {
		t.Parallel()
		testTreeWatchIgnoresIbudoWrites(t, func(root string) string {
			return filepath.Join(filepath.Dir(root), strings.ToLower(filepath.Base(root)))
		})
	})
}

func testTreeWatchIgnoresIbudoWrites(t *testing.T, spell func(string) string) {
	root := filepath.Join(t.TempDir(), "Home")
	_, state, err := loginServerPaths(root, "Ibudo")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(state, 0700); err != nil {
		t.Fatal(err)
	}
	logs := filepath.Join(root, "Library", "Logs", "Ibudo")
	if err := os.MkdirAll(logs, 0700); err != nil {
		t.Fatal(err)
	}
	watched := spell(root)
	if _, err := os.Stat(watched); err != nil {
		t.Skip("case-sensitive volume")
	}
	h, err := newHostServices(state, "epoch")
	if err != nil {
		t.Fatal(err)
	}
	watch := func(ctx context.Context, after uint64, path string) (uint64, *hostapi.Error) {
		t.Helper()
		payload, err := json.Marshal(map[string]any{"root": watched, "after": after, "path": path})
		if err != nil {
			t.Fatal(err)
		}
		reply := h.execute(ctx, hostapi.Request{Version: hostapi.Version, ID: "watch", Identity: &h.identity, Method: "files.watch", Payload: payload})
		if reply.Error != nil {
			return 0, reply.Error
		}
		var result struct{ After uint64 }
		if err := json.Unmarshal(reply.Result, &result); err != nil {
			t.Fatal(err)
		}
		return result.After, nil
	}
	// FSEvents can deliver a late event for the root listing after the fixture's
	// own writes. Only a wake in another directory, or a rescan, breaks the exclusion.
	expectNoWake := func(cause string, cursor uint64) uint64 {
		t.Helper()
		ctx, cancel := context.WithTimeout(context.Background(), 250*time.Millisecond)
		defer cancel()
		for {
			payload, err := json.Marshal(map[string]any{"root": watched, "after": cursor, "path": ""})
			if err != nil {
				t.Fatal(err)
			}
			reply := h.execute(ctx, hostapi.Request{Version: hostapi.Version, ID: "watch", Identity: &h.identity, Method: "files.watch", Payload: payload})
			if reply.Error != nil {
				if reply.Error.Code != "cancelled" {
					t.Fatalf("%s: watch failed: %+v", cause, reply.Error)
				}
				return cursor
			}
			var result struct {
				After       uint64
				Directories *[]string
			}
			if err := json.Unmarshal(reply.Result, &result); err != nil {
				t.Fatal(err)
			}
			if result.Directories == nil || slices.ContainsFunc(*result.Directories, func(dir string) bool { return dir != "." }) {
				t.Fatalf("%s woke tree watch: %s", cause, reply.Result)
			}
			cursor = result.After
		}
	}
	cursor, failure := watch(context.Background(), 0, "")
	if failure != nil || cursor == 0 {
		t.Fatalf("watch baseline: cursor %d, error %+v", cursor, failure)
	}
	// Drain the fixture's own events before checking the trace-only wakeup.
	if err := os.WriteFile(filepath.Join(root, "fixture-ready"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	for drained := false; !drained; {
		ctx, cancel := context.WithTimeout(context.Background(), 250*time.Millisecond)
		next, failure := watch(ctx, cursor, "")
		cancel()
		if drained = failure != nil; !drained {
			cursor = next
		}
	}
	search, err := json.Marshal(map[string]any{"root": watched})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	reply := h.execute(ctx, hostapi.Request{Version: hostapi.Version, ID: "search", Identity: &h.identity, Method: "files.index.open", Payload: search})
	if reply.Error == nil {
		t.Fatal("cancelled search succeeded")
	}
	cursor = expectNoWake("a "+reply.Error.Code+" search", cursor)

	for _, path := range []string{
		h.trace.Path(),
		filepath.Join(filepath.Dir(state), "server.sqlite-wal"),
		filepath.Join(logs, "runtime.trace.ndjson"),
	} {
		if err := os.WriteFile(path, nil, 0600); err != nil {
			t.Fatal(err)
		}
	}
	cursor = expectNoWake("an owner database or runtime trace write", cursor)

	if err := os.WriteFile(filepath.Join(root, "new.txt"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel = context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	next, failure := watch(ctx, cursor, "")
	if failure != nil || next <= cursor {
		t.Fatalf("user file did not wake tree watch: cursor %d -> %d, error %+v", cursor, next, failure)
	}

	resolved, err := filepath.EvalSymlinks(state)
	if err != nil {
		t.Fatal(err)
	}
	if got := files.TreeWatchExclusions(filepath.Dir(resolved), resolved); len(got) != 1 || got[0] != resolved {
		t.Fatalf("a watch rooted at the app directory should exclude its state directory, got %v", got)
	}
}

func filesCall(t *testing.T, method string, payload any) (json.RawMessage, string) {
	t.Helper()
	data, _ := json.Marshal(payload)
	h := &hostServices{identity: hostapi.Identity{ServerID: "owner", Epoch: "epoch"}}
	value, code := h.executeFiles(context.Background(), method, data)
	encoded, _ := json.Marshal(value)
	return encoded, code
}
func TestHostFilesReadContainedSymlinkAndRevision(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	file := filepath.Join(root, "hello.txt")
	if err := os.WriteFile(file, []byte("hello"), 0600); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(root, "link.txt")
	if err := os.Symlink(file, link); err != nil {
		t.Fatal(err)
	}
	req := map[string]any{"root": root, "path": link, "offset": 0, "max_bytes": 3, "encoding": "base64"}
	data, code := filesCall(t, "files.read", req)
	if code != "" {
		t.Fatalf("read: %s", code)
	}
	var chunk struct {
		Data     []byte
		Revision string
		HasMore  bool
	}
	if err := json.Unmarshal(data, &chunk); err != nil {
		t.Fatal(err)
	}
	if string(chunk.Data) != "hel" || !chunk.HasMore {
		t.Fatalf("%s", data)
	}
	if err := os.WriteFile(file, []byte("changed"), 0600); err != nil {
		t.Fatal(err)
	}
	req["offset"], req["expected_revision"] = 3, chunk.Revision
	if _, code = filesCall(t, "files.read", req); code != "file_changed" {
		t.Fatalf("revision: %s", code)
	}
	outside := filepath.Join(t.TempDir(), "secret")
	if err := os.WriteFile(outside, []byte("secret"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(link); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, link); err != nil {
		t.Fatal(err)
	}
	if _, code = filesCall(t, "files.stat", map[string]any{"root": root, "path": link}); code != "invalid_path" {
		t.Fatalf("escape: %s", code)
	}
}
func TestHostFilesListingBounds(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	for i := 0; i < 2100; i++ {
		if err := os.WriteFile(filepath.Join(root, fmt.Sprintf("file-%04d", i)), nil, 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Mkdir(filepath.Join(root, "node_modules"), 0700); err != nil {
		t.Fatal(err)
	}
	data, code := filesCall(t, "files.list", map[string]any{"root": root, "path": root, "noise": []string{"node_modules"}})
	if code != "" {
		t.Fatal(code)
	}
	var listing struct {
		Entries []any
		Token   string
		Pages   int
	}
	_ = json.Unmarshal(data, &listing)
	for page := 0; page < listing.Pages; page++ {
		data, code = filesCall(t, "files.page", map[string]any{"root": root, "token": listing.Token, "page": page})
		if code != "" {
			t.Fatal(code)
		}
		var entries []any
		_ = json.Unmarshal(data, &entries)
		listing.Entries = append(listing.Entries, entries...)
	}
	if len(listing.Entries) != 2100 {
		t.Fatalf("entries %d", len(listing.Entries))
	}
}

func TestHostFilesListHonoursTheHiddenAndNoiseFilters(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	for _, name := range []string{"a.txt", ".hidden", "Icon\r"} {
		if err := os.WriteFile(filepath.Join(root, name), nil, 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Mkdir(filepath.Join(root, "node_modules"), 0700); err != nil {
		t.Fatal(err)
	}
	count := func(showHidden bool, noise ...string) int {
		t.Helper()
		data, code := filesCall(t, "files.list", map[string]any{"root": root, "path": root, "showHidden": showHidden, "noise": noise})
		if code != "" {
			t.Fatal(code)
		}
		var listing struct {
			Entries []any
			Omitted []string
			Pages   int
		}
		_ = json.Unmarshal(data, &listing)
		if listing.Pages != 0 {
			t.Fatalf("a small listing fits the reply: %s", data)
		}
		if len(listing.Omitted) != 1 || listing.Omitted[0] != "Icon\r" {
			t.Fatalf("omitted: %q", listing.Omitted)
		}
		return len(listing.Entries)
	}
	if got := count(false, "node_modules"); got != 1 {
		t.Fatalf("filtered: %d", got)
	}
	if got := count(true); got != 3 {
		t.Fatalf("unfiltered: %d", got)
	}
}

func TestHostFilesWatchReportsChangedParentDirectories(t *testing.T) {
	t.Parallel()
	type change struct {
		After                  uint64
		Changed                bool
		Directories            []string
		InvalidatedDirectories []string
	}
	check := func(name string, mutate func(t *testing.T, root string), wantDirectories, wantInvalidated []string) {
		// Reports false when the watch asked for a rescan instead of naming directories.
		attempt := func(t *testing.T) bool {
			// FSEvents can report an operation again after the first watch returns.
			// Give each operation its own root so earlier operations cannot satisfy its assertions.
			fixture := t.TempDir()
			setup := filepath.Join(fixture, "Setup")
			root := filepath.Join(fixture, "Root")
			expanded := filepath.Join(setup, "Expanded")
			for _, dir := range []string{expanded, filepath.Join(setup, "Collapsed", "Deep")} {
				if err := os.MkdirAll(dir, 0700); err != nil {
					t.Fatal(err)
				}
			}
			if err := os.WriteFile(filepath.Join(expanded, "file"), nil, 0600); err != nil {
				t.Fatal(err)
			}
			// FSEvents can carry a child's creation flag into a later metadata
			// event. Create the children outside the watched path.
			if err := os.Rename(setup, root); err != nil {
				t.Fatal(err)
			}

			watch := func(after uint64, timeout time.Duration) (change, string) {
				t.Helper()
				ctx, cancel := context.WithTimeout(t.Context(), timeout)
				defer cancel()
				payload, _ := json.Marshal(map[string]any{"root": root, "after": after})
				result, code := (&hostServices{}).executeFiles(ctx, "files.watch", payload)
				data, _ := json.Marshal(result)
				var value change
				if err := json.Unmarshal(data, &value); code == "" && (err != nil || value.After == 0) {
					t.Fatalf("watch: %s %s (%v)", code, data, err)
				}
				return value, code
			}
			baseline, code := watch(0, 2*time.Second)
			if code != "" {
				t.Fatal(code)
			}
			// FSEvents may assign IDs to the fixture's creations after the baseline.
			cursor := baseline.After
			for {
				next, code := watch(cursor, 500*time.Millisecond)
				if code == "cancelled" {
					break
				}
				if code != "" || next.After <= cursor {
					t.Fatalf("drain: %+v %s", next, code)
				}
				cursor = next.After
			}

			mutate(t, root)
			directories := make(map[string]bool)
			invalidated := make(map[string]bool)
			deadline := time.Now().Add(2 * time.Second)
			for time.Now().Before(deadline) {
				next, code := watch(cursor, time.Until(deadline))
				if code == "cancelled" {
					break
				}
				if code != "" || !next.Changed || next.After <= cursor {
					t.Fatalf("watch: %+v %s", next, code)
				}
				cursor = next.After
				if next.Directories == nil {
					// A rescan answer. The watcher gives one when FSEvents delivers the
					// creation of Root itself late, because that event's parent lies
					// outside the watched root. It proves nothing about this operation.
					return false
				}
				for _, path := range next.Directories {
					if !slices.Contains(wantDirectories, path) {
						t.Fatalf("unexpected listing %q in %+v", path, next)
					}
					directories[path] = true
				}
				for _, path := range next.InvalidatedDirectories {
					if !slices.Contains(wantInvalidated, path) {
						t.Fatalf("unexpected invalidation %q in %+v", path, next)
					}
					invalidated[path] = true
				}
				if len(directories) == len(wantDirectories) && len(invalidated) == len(wantInvalidated) {
					return true
				}
			}
			t.Fatalf("got listings %v and invalidations %v, want %v and %v",
				directories, invalidated, wantDirectories, wantInvalidated)
			return false
		}
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			for range 3 {
				if attempt(t) {
					return
				}
			}
			t.Fatal("the watch asked for a rescan on every attempt")
		})
	}
	for _, step := range []struct {
		name, path, directory string
	}{
		{"create deep file", "Collapsed/Deep/log", "Collapsed/Deep"},
		{"create root file", "added", "."},
		{"modify file", "Expanded/file", "Expanded"},
	} {
		check(step.name, func(t *testing.T, root string) {
			if err := os.WriteFile(filepath.Join(root, step.path), []byte("new size"), 0600); err != nil {
				t.Fatal(err)
			}
		}, []string{step.directory}, nil)
	}
	check("replace directory", func(t *testing.T, root string) {
		fixture := filepath.Dir(root)
		expanded := filepath.Join(root, "Expanded")
		replacement := filepath.Join(fixture, "Replacement")
		if err := os.MkdirAll(filepath.Join(replacement, "Nested"), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.Rename(expanded, filepath.Join(fixture, "Original")); err != nil {
			t.Fatal(err)
		}
		if err := os.Rename(replacement, expanded); err != nil {
			t.Fatal(err)
		}
	}, []string{".", "Expanded"}, []string{"Expanded"})
	check("create deep directory", func(t *testing.T, root string) {
		if err := os.Mkdir(filepath.Join(root, "Collapsed", "Deep", "Temporary"), 0700); err != nil {
			t.Fatal(err)
		}
	}, []string{"Collapsed/Deep", "Collapsed/Deep/Temporary"}, []string{"Collapsed/Deep/Temporary"})
	check("change directory permissions", func(t *testing.T, root string) {
		expanded := filepath.Join(root, "Expanded")
		if err := os.Chmod(expanded, 0500); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() {
			if err := os.Chmod(expanded, 0700); err != nil {
				t.Error(err)
			}
		})
	}, []string{"Expanded"}, nil)
	check("rename directory", func(t *testing.T, root string) {
		if err := os.Rename(filepath.Join(root, "Expanded"), filepath.Join(root, "Collapsed", "Deep", "Renamed")); err != nil {
			t.Fatal(err)
		}
	}, []string{".", "Expanded", "Collapsed/Deep", "Collapsed/Deep/Renamed"}, []string{"Expanded", "Collapsed/Deep/Renamed"})
}

func TestHostFilesPreviewWatchWithDifferentRootCase(t *testing.T) {
	t.Parallel()
	parent := t.TempDir()
	root := filepath.Join(parent, "Home")
	if err := os.Mkdir(root, 0700); err != nil {
		t.Fatal(err)
	}
	alias := filepath.Join(parent, "home")
	if _, err := os.Stat(alias); os.IsNotExist(err) {
		t.Skip("case-sensitive volume")
	} else if err != nil {
		t.Fatal(err)
	}
	checkWatch := func(t *testing.T, name string, change func()) {
		t.Helper()
		req := map[string]any{"root": alias, "path": filepath.Join(alias, name), "after": 0}
		data, code := filesCall(t, "files.watch", req)
		var baseline struct{ After uint64 }
		if err := json.Unmarshal(data, &baseline); code != "" || err != nil || baseline.After == 0 {
			t.Fatalf("watch baseline: %s %s (%v)", code, data, err)
		}
		change()
		ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
		defer cancel()
		req["after"] = baseline.After
		payload, _ := json.Marshal(req)
		h := &hostServices{}
		result, code := h.executeFiles(ctx, "files.watch", payload)
		data, _ = json.Marshal(result)
		var next struct{ Changed bool }
		if err := json.Unmarshal(data, &next); code != "" || err != nil || !next.Changed {
			t.Fatalf("watch after target change: %s %s (%v)", code, data, err)
		}
	}
	t.Run("missing file", func(t *testing.T) {
		checkWatch(t, "fixture-ready", func() {
			path := filepath.Join(root, "fixture-ready")
			if err := os.WriteFile(path, nil, 0600); err != nil {
				t.Fatal(err)
			}
			// Replay the events when the leaf is still absent from disk.
			if err := os.Remove(path); err != nil {
				t.Fatal(err)
			}
		})
	})
	t.Run("existing directory", func(t *testing.T) {
		path := filepath.Join(root, "Folder")
		if err := os.Mkdir(path, 0700); err != nil {
			t.Fatal(err)
		}
		checkWatch(t, "folder", func() {
			if err := os.Chmod(path, 0750); err != nil {
				t.Fatal(err)
			}
		})
	})
}

func TestHostFilesPreviewWatchFollowsContainedSymlink(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	target := filepath.Join(root, "target.txt")
	link := filepath.Join(root, "link.txt")
	if err := os.WriteFile(target, []byte("before"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, link); err != nil {
		t.Fatal(err)
	}
	data, code := filesCall(t, "files.watch", map[string]any{"root": root, "path": link, "after": 0})
	if code != "" {
		t.Fatal(code)
	}
	var baseline struct{ After uint64 }
	_ = json.Unmarshal(data, &baseline)
	if err := os.WriteFile(target, []byte("after"), 0600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	payload, _ := json.Marshal(map[string]any{"root": root, "path": link, "after": baseline.After})
	h := &hostServices{identity: hostapi.Identity{ServerID: "owner", Epoch: "epoch"}}
	result, code := h.executeFiles(ctx, "files.watch", payload)
	if code != "" {
		t.Fatal(code)
	}
	data, _ = json.Marshal(result)
	var next struct{ Changed bool }
	_ = json.Unmarshal(data, &next)
	if !next.Changed {
		t.Fatalf("%s", data)
	}
}

func TestHostFilesListRejectsFIFOWithoutBlocking(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	fifo := filepath.Join(root, "pipe")
	if err := syscall.Mkfifo(fifo, 0600); err != nil {
		t.Fatal(err)
	}
	done := make(chan string, 1)
	go func() {
		_, code := filesCall(t, "files.list", map[string]any{"root": root, "path": fifo})
		done <- code
	}()
	select {
	case code := <-done:
		if code != "not_directory" {
			t.Fatal(code)
		}
	case <-time.After(time.Second):
		t.Fatal("FIFO blocked filesystem listing")
	}
}

func TestHostFilesResolveFollowsLinksOutsideAnyRoot(t *testing.T) {
	t.Parallel()
	root, outside := t.TempDir(), t.TempDir()
	// t.TempDir can sit behind a symlink (/var on macOS); resolve compares real paths.
	realOutside, err := filepath.EvalSymlinks(outside)
	if err != nil {
		t.Fatal(err)
	}
	target := filepath.Join(realOutside, "real.txt")
	if err := os.WriteFile(target, []byte("x"), 0600); err != nil {
		t.Fatal(err)
	}
	escaping := filepath.Join(root, "escaping")
	if err := os.Symlink(target, escaping); err != nil {
		t.Fatal(err)
	}
	plain := filepath.Join(root, "plain.txt")
	if err := os.WriteFile(plain, []byte("y"), 0600); err != nil {
		t.Fatal(err)
	}
	for path, want := range map[string]string{escaping: target, plain: ""} {
		data, code := filesCall(t, "files.resolve", map[string]any{"path": path})
		var got struct{ Path, Kind string }
		if code != "" || json.Unmarshal(data, &got) != nil || got.Kind != "file" {
			t.Fatalf("%s: %s %s", path, code, data)
		}
		if want != "" && got.Path != want {
			t.Fatalf("%s resolved to %s, want %s", path, got.Path, want)
		}
	}
	if _, code := filesCall(t, "files.resolve", map[string]any{"path": filepath.Join(root, "missing")}); code != "not_found" {
		t.Fatalf("missing: %s", code)
	}
	if _, code := filesCall(t, "files.resolve", map[string]any{"path": "relative/path"}); code != "invalid_path" {
		t.Fatalf("relative: %s", code)
	}
}

func TestHostFilesMkdirIsAdvertisedAndReportsExistingNames(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	var err error
	s.host, err = newHostServices(s.dir, "mkdir")
	if err != nil {
		t.Fatal(err)
	}
	s.host.owner = s
	info := hostExchange(t, s, hostapi.Request{Version: 1, ID: "info", Method: "server.info"})
	var caps hostapi.Info
	if err := json.Unmarshal(info.Result, &caps); err != nil || !slices.Contains(caps.Methods, "files.mkdir") {
		t.Fatal("files.mkdir is not advertised", err)
	}
	folder := filepath.Join(t.TempDir(), "new")
	payload, err := json.Marshal(map[string]any{"path": folder})
	if err != nil {
		t.Fatal(err)
	}
	mkdir := hostapi.Request{Version: 1, ID: "mkdir", Method: "files.mkdir", Identity: &s.host.identity, Payload: payload}
	response := hostExchange(t, s, mkdir)
	var made struct{ Kind string }
	if response.Error != nil || json.Unmarshal(response.Result, &made) != nil || made.Kind != "directory" {
		t.Fatalf("mkdir: %s %+v", response.Result, response.Error)
	}
	if stat, err := os.Stat(folder); err != nil || !stat.IsDir() {
		t.Fatal("folder was not created", err)
	}
	if again := hostExchange(t, s, mkdir); again.Error == nil || again.Error.Code != "exists" {
		t.Fatalf("second mkdir: %+v", again.Error)
	}
}
