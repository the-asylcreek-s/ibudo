package server

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"syscall"
	"testing"
	"time"
)

func linkArguments(tab, source, text string) string {
	data, _ := json.Marshal(map[string]any{"workspaceTabID": tab, "sourcePaneID": source, "text": text})
	return string(data)
}

// linkFixture is a tree on disk, with its real path so symlinked temp roots
// do not blur the expected paths.
type linkFixture struct{ root, outside string }

func newLinkFixture(t *testing.T) linkFixture {
	t.Helper()
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	f := linkFixture{root: filepath.Join(base, "root"), outside: filepath.Join(base, "outside")}
	for _, dir := range []string{f.root, filepath.Join(f.root, "sub"), filepath.Join(f.root, "sub/deep"), filepath.Join(f.root, "folder"), f.outside} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	for _, file := range []string{"a.txt", "sub/b.txt", "with space.txt"} {
		if err := os.WriteFile(filepath.Join(f.root, file), []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(f.outside, "real.txt"), []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	for name, target := range map[string]string{
		"inside":   "a.txt",
		"escaping": filepath.Join(f.outside, "real.txt"),
		"dangling": "nowhere",
		"loop":     "loop",
		"linkdir":  f.outside,
	} {
		if err := os.Symlink(target, filepath.Join(f.root, name)); err != nil {
			t.Fatal(err)
		}
	}
	if err := syscall.Mkfifo(filepath.Join(f.root, "pipe"), 0o644); err != nil {
		t.Fatal(err)
	}
	return f
}

// linkHost is paneCreateHost with pane p1 started in the fixture's root.
func linkHost(t *testing.T, f linkFixture) *hostServices {
	t.Helper()
	return linkHostOwned(t, f, false)
}

// linkHostOwned is linkHost, optionally with an owner so a shell's reported directory can be set.
func linkHostOwned(t *testing.T, f linkFixture, withOwner bool) *hostServices {
	t.Helper()
	h := paneCreateHost(t, withOwner)
	sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = replace(payload, '/work/p1', ?) WHERE id = 'p1'`, f.root)
	return h
}

func previewLocationOf(t *testing.T, h *hostServices, paneID string) (path, root string) {
	t.Helper()
	var payload struct {
		FilePreviewContext struct {
			Location struct{ Path, RootPath string }
		}
	}
	if err := json.Unmarshal([]byte(paneRowByID(t, h, paneID).Payload), &payload); err != nil {
		t.Fatal(err)
	}
	return payload.FilePreviewContext.Location.Path, payload.FilePreviewContext.Location.RootPath
}

func TestSessionLinkOpenLocal(t *testing.T) {
	t.Parallel()
	f := newLinkFixture(t)
	outsideReal := filepath.Join(f.outside, "real.txt")
	for _, tc := range []struct {
		name, text string
		reported   string // the directory the shell reports
		code       string
		line       string
		path, root string
		folder     string // the reply names a folder and nothing is written
	}{
		{name: "plain file", text: filepath.Join(f.root, "a.txt"), path: filepath.Join(f.root, "a.txt"), root: f.root},
		{name: "relative to the pane directory", text: "sub/b.txt", path: filepath.Join(f.root, "sub/b.txt"), root: f.root},
		{name: "relative to the shell's reported directory", text: "b.txt", reported: filepath.Join(f.root, "sub"),
			path: filepath.Join(f.root, "sub/b.txt"), root: filepath.Join(f.root, "sub")},
		{name: "dot dot", text: "../a.txt", reported: filepath.Join(f.root, "sub"), path: filepath.Join(f.root, "a.txt"), root: f.root},
		{name: "the reported directory with a trailing slash", text: "b.txt", reported: filepath.Join(f.root, "sub") + "/",
			path: filepath.Join(f.root, "sub/b.txt"), root: filepath.Join(f.root, "sub")},
		{name: "line and column", text: "a.txt:12:3", path: filepath.Join(f.root, "a.txt"), root: f.root, line: "12"},
		{name: "line only", text: "sub/b.txt:7", path: filepath.Join(f.root, "sub/b.txt"), root: f.root, line: "7"},
		{name: "file URL", text: "file://" + strings.ReplaceAll(filepath.Join(f.root, "with space.txt"), " ", "%20") + ":4",
			path: filepath.Join(f.root, "with space.txt"), root: f.root, line: "4"},
		{name: "file outside the pane directory", text: outsideReal, path: outsideReal, root: f.outside},
		{name: "link inside the root keeps its name", text: "inside", path: filepath.Join(f.root, "inside"), root: f.root},
		{name: "link leaving the root opens its target", text: "escaping", path: outsideReal, root: f.outside},
		{name: "folder", text: "folder", folder: filepath.Join(f.root, "folder")},
		{name: "folder with a line", text: "folder:3", folder: filepath.Join(f.root, "folder")},
		{name: "nested folder with a trailing slash", text: "sub/deep/", folder: filepath.Join(f.root, "sub/deep")},
		{name: "the pane's folder itself", text: ".", reported: filepath.Join(f.root, "sub") + "/", folder: filepath.Join(f.root, "sub")},
		{name: "link to a folder elsewhere keeps its name", text: "linkdir", folder: filepath.Join(f.root, "linkdir")},
		{name: "folder outside the pane directory", text: f.outside, code: "link_folder_outside_root"},
		{name: "missing", text: "nope.txt", code: "link_not_found"},
		{name: "path through a file", text: "a.txt/x", code: "link_not_found"},
		{name: "dangling link", text: "dangling", code: "link_not_found"},
		{name: "link loop", text: "loop", code: "link_loop"},
		{name: "fifo", text: "pipe", code: "link_not_regular"},
		{name: "url", text: "https://example.com/a.txt", code: "link_not_a_file"},
		{name: "mailto", text: "mailto:a@b.c", code: "link_not_a_file"},
		{name: "file URL without a path", text: "file:relative.txt", code: "link_not_a_file"},
		{name: "colon and a number", text: ":42", code: "link_not_a_file"},
		{name: "other user's home", text: "~other/a.txt", code: "link_unresolved"},
		{name: "variable", text: "$HOME/a.txt", code: "link_unresolved"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := linkHostOwned(t, f, tc.reported != "")
			if tc.reported != "" {
				setReportedCWD(h, "p1", tc.reported)
			}
			before, counter := sessionRead(t, h), h.sessionCounter
			if tc.folder != "" {
				assertLinkFolder(t, h, linkArguments("t1", "p1", tc.text), tc.folder)
				return
			}
			pinSessionIDs(t, h, "N1")
			reply, code := runCommand(h, "c1", "link.open", linkArguments("t1", "p1", tc.text))
			if code != tc.code {
				t.Fatalf("got %q, want %q", code, tc.code)
			}
			if code != "" {
				if !reflect.DeepEqual(sessionRead(t, h).Snapshot, before.Snapshot) || h.sessionCounter != counter {
					t.Fatal("a refusal wrote")
				}
				if _, ok := h.sessionReceipts.byID["c1"]; ok {
					t.Fatal("a refusal left a receipt")
				}
				return
			}
			want := map[string]string{"paneID": "N1", "slotID": "s1", "outcome": "created"}
			if tc.line != "" {
				want["line"] = tc.line
			}
			if !reflect.DeepEqual(reply.Created, want) {
				t.Fatal(reply.Created)
			}
			if path, root := previewLocationOf(t, h, "N1"); path != tc.path || root != tc.root {
				t.Fatalf("preview at %q rooted at %q, want %q rooted at %q", path, root, tc.path, tc.root)
			}
			if got := storedLayout(t, h, "t1").SlotRecords[0]; !reflect.DeepEqual(got.ContentIDs, []string{"p1", "N1"}) {
				t.Fatal("the preview is not in the source pane's slot", got.ContentIDs)
			}
		})
	}
}

func TestSessionLinkOpenTilde(t *testing.T) {
	f := newLinkFixture(t)
	t.Setenv("HOME", f.root)
	h := linkHostOwned(t, f, true)
	setReportedCWD(h, "p1", f.outside)
	pinSessionIDs(t, h, "N1")
	// The pane's own directory is elsewhere: ~ is the home directory.
	reply, code := runCommand(h, "c1", "link.open", linkArguments("t1", "p1", "~/sub/b.txt"))
	if code != "" {
		t.Fatal(code)
	}
	if path, root := previewLocationOf(t, h, reply.Created["paneID"]); path != filepath.Join(f.root, "sub/b.txt") || root != f.root+"/sub" {
		t.Fatal(path, root)
	}
}

func TestSessionLinkOpenWithoutADirectory(t *testing.T) {
	f := newLinkFixture(t)
	// Neither the tab's first terminal (p1, in the root) nor the home directory
	// stands in for a pane that has no directory of its own.
	t.Setenv("HOME", f.root)
	h := linkHost(t, f)
	sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = replace(payload, ',"terminalContext":{"requestedCWD":"/work/p2"}', '') WHERE id = 'p2'`)
	assertLinkRefused(t, h, linkArguments("t1", "p2", "a.txt"), "link_unresolved")
	assertLinkRefused(t, h, linkArguments("t1", "p2", filepath.Join(f.root, "folder")), "link_folder_outside_root")
	reply, code := runCommand(h, "ok", "link.open", linkArguments("t1", "p2", filepath.Join(f.root, "sub/b.txt")))
	if code != "" {
		t.Fatal(code)
	}
	if path, root := previewLocationOf(t, h, reply.Created["paneID"]); path != filepath.Join(f.root, "sub/b.txt") || root != filepath.Join(f.root, "sub") {
		t.Fatal(path, root)
	}
}

// assertLinkFolder checks a folder answer: it writes nothing, and a retry gets it again.
func assertLinkFolder(t *testing.T, h *hostServices, arguments, folder string) {
	t.Helper()
	before, counter, batches := sessionRead(t, h), h.sessionCounter, batchCount(t, h)
	reply, code := runCommand(h, "folder", "link.open", arguments)
	if code != "" {
		t.Fatal(code)
	}
	if want := map[string]string{"outcome": "folder", "path": folder}; !reflect.DeepEqual(reply.Created, want) || reply.Sequence != counter {
		t.Fatal(reply)
	}
	if again, code := runCommand(h, "folder", "link.open", arguments); code != "" || !reflect.DeepEqual(again, reply) {
		t.Fatal("the retry did not return the first reply", code, again)
	}
	if !reflect.DeepEqual(sessionRead(t, h).Snapshot, before.Snapshot) || h.sessionCounter != counter || batchCount(t, h) != batches {
		t.Fatal("a folder answer wrote")
	}
}

func assertLinkRefused(t *testing.T, h *hostServices, arguments, want string) {
	t.Helper()
	before, counter := sessionRead(t, h), h.sessionCounter
	if _, code := runCommand(h, "refused", "link.open", arguments); code != want {
		t.Fatalf("%s: got %q, want %q", arguments, code, want)
	}
	if !reflect.DeepEqual(sessionRead(t, h).Snapshot, before.Snapshot) || h.sessionCounter != counter {
		t.Fatal("a refusal wrote")
	}
	if _, ok := h.sessionReceipts.byID["refused"]; ok {
		t.Fatal("a refusal left a receipt")
	}
}

func TestSessionLinkOpenRefusals(t *testing.T) {
	t.Parallel()
	f := newLinkFixture(t)
	for _, tc := range []struct{ name, arguments, code string }{
		{"unknown field", `{"workspaceTabID":"t1","sourcePaneID":"p1","text":"a.txt","line":3}`, "invalid_request"},
		{"not an object", `[]`, "invalid_request"},
		{"missing tab", linkArguments("", "p1", "a.txt"), "invalid_request"},
		{"text over the limit", linkArguments("t1", "p1", strings.Repeat("a", 4097)), "invalid_request"},
		{"missing tab row", linkArguments("nope", "p1", "a.txt"), "tab_not_found"},
		{"missing source pane", linkArguments("t1", "nope", "a.txt"), "source_pane_not_found"},
		{"source pane of another tab", linkArguments("t1", "ssh1", "a.txt"), "source_pane_not_in_tab"},
		{"ssh source without a connection", linkArguments("t2", "ssh1", "a.txt"), "helper_unavailable"},
		{"ssh source and text that is no file", linkArguments("t2", "ssh1", "https://example.com"), "link_not_a_file"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			assertLinkRefused(t, linkHost(t, f), tc.arguments, tc.code)
		})
	}
	t.Run("text of exactly the limit is checked, and a name the system cannot look up is unresolvable", func(t *testing.T) {
		assertLinkRefused(t, linkHost(t, f), linkArguments("t1", "p1", strings.Repeat("a", 4096)), "link_unresolvable")
	})
	t.Run("source that is a file preview", func(t *testing.T) {
		h := linkHost(t, f)
		sessionSQL(t, h, `UPDATE session_pane_tabs SET kind = 'filePreview' WHERE id = 'p2'`)
		assertLinkRefused(t, h, linkArguments("t1", "p2", "a.txt"), "invalid_request")
	})
}

func TestSessionLinkOpenReusesAnExistingPreview(t *testing.T) {
	t.Parallel()
	f := newLinkFixture(t)
	h := linkHost(t, f)
	first, code := runCommand(h, "c1", "link.open", linkArguments("t1", "p1", "a.txt:5"))
	if code != "" || first.Created["outcome"] != "created" {
		t.Fatal(code, first)
	}
	other, code := runCommand(h, "c2", "link.open", linkArguments("t1", "p1", "inside"))
	if code != "" || other.Created["outcome"] != "created" {
		t.Fatal("a link keeps its own name, so it is another file", code, other)
	}
	counter, batches := h.sessionCounter, batchCount(t, h)
	reused, code := runCommand(h, "c3", "link.open", linkArguments("t1", "p1", filepath.Join(f.root, "a.txt")+":9"))
	if code != "" || reused.Created["outcome"] != "reused" || reused.Created["paneID"] != first.Created["paneID"] ||
		reused.Created["line"] != "9" || reused.Sequence != counter {
		t.Fatal(code, reused)
	}
	if h.sessionCounter != counter || batchCount(t, h) != batches {
		t.Fatal("a reused preview wrote")
	}
}

func TestSessionLinkOpenRetryDoesNotCheckAgain(t *testing.T) {
	f := newLinkFixture(t)
	h := linkHost(t, f)
	arguments := linkArguments("t1", "p1", "a.txt:2")
	first, code := runCommand(h, "c1", "link.open", arguments)
	if code != "" {
		t.Fatal(code)
	}
	if err := os.Remove(filepath.Join(f.root, "a.txt")); err != nil {
		t.Fatal(err)
	}
	counter := h.sessionCounter
	if again, code := runCommand(h, "c1", "link.open", arguments); code != "" || !reflect.DeepEqual(again, first) {
		t.Fatal("the retry did not return the first reply", code, again)
	}
	if _, code := runCommand(h, "c1", "link.open", linkArguments("t1", "p1", "sub/b.txt")); code != "command_id_reused" {
		t.Fatal(code)
	}
	if h.sessionCounter != counter {
		t.Fatal("a retry wrote")
	}
	// A new command id checks the file again.
	if _, code := runCommand(h, "c2", "link.open", arguments); code != "link_not_found" {
		t.Fatal(code)
	}
}

// wrapLinkPrepare replaces link.open's prepare for one test. Run it before
// any command starts and let every command finish before the test ends.
func wrapLinkPrepare(t *testing.T, wrap func(prepare sessionPrepareFunc) sessionPrepareFunc) {
	t.Helper()
	original := sessionCommands["link.open"]
	patched := original
	patched.prepare = wrap(original.prepare)
	sessionCommands["link.open"] = patched
	t.Cleanup(func() { sessionCommands["link.open"] = original })
}

func TestSessionLinkOpenHoldsNoLockWhileChecking(t *testing.T) {
	f := newLinkFixture(t)
	h := linkHost(t, f)
	entered, release := make(chan struct{}), make(chan struct{})
	wrapLinkPrepare(t, func(prepare sessionPrepareFunc) sessionPrepareFunc {
		return func(ctx context.Context, h *hostServices, arguments json.RawMessage) (json.RawMessage, error) {
			prepared, err := prepare(ctx, h, arguments)
			close(entered)
			<-release
			return prepared, err
		}
	})
	done := make(chan string)
	go func() {
		_, code := runCommand(h, "link", "link.open", linkArguments("t1", "p1", "a.txt"))
		done <- code
	}()
	<-entered
	renamed := make(chan string)
	go func() {
		_, code := runCommand(h, "rename", "pane.rename", renameArguments("p2", "Busy"))
		renamed <- code
	}()
	select {
	case code := <-renamed:
		if code != "" {
			t.Fatal(code)
		}
	case <-time.After(5 * time.Second):
		close(release)
		t.Fatal("a command waited on the check")
	}
	close(release)
	if code := <-done; code != "" {
		t.Fatal(code)
	}
}

func TestSessionLinkOpenSourceChangesDuringTheCheck(t *testing.T) {
	f := newLinkFixture(t)
	for _, tc := range []struct{ name, sql string }{
		{"pane deleted", `DELETE FROM session_pane_tabs WHERE id = 'p1'`},
		{"pane moved to another tab", `UPDATE session_pane_tabs SET workspace_tab_id = 't3' WHERE id = 'p1'`},
		{"pane changed kind", `UPDATE session_pane_tabs SET kind = 'sshTerminal' WHERE id = 'p1'`},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := linkHost(t, f)
			wrapLinkPrepare(t, func(prepare sessionPrepareFunc) sessionPrepareFunc {
				return func(ctx context.Context, h *hostServices, arguments json.RawMessage) (json.RawMessage, error) {
					prepared, err := prepare(ctx, h, arguments)
					sessionSQL(t, h, tc.sql)
					return prepared, err
				}
			})
			counter := h.sessionCounter
			if _, code := runCommand(h, "c1", "link.open", linkArguments("t1", "p1", "a.txt")); code != "stale_context" {
				t.Fatal(code)
			}
			if h.sessionCounter != counter || len(sessionRead(t, h).Snapshot.PaneTabs) > len(paneCreateSnapshot().PaneTabs) {
				t.Fatal("a stale command wrote")
			}
			if _, ok := h.sessionReceipts.byID["c1"]; ok {
				t.Fatal("a refusal left a receipt")
			}
		})
	}
}

func TestSessionLinkOpenTimesOut(t *testing.T) {
	f := newLinkFixture(t)
	h := linkHost(t, f)
	previous := sessionPrepareTimeout
	sessionPrepareTimeout = 50 * time.Millisecond
	t.Cleanup(func() { sessionPrepareTimeout = previous })
	release := make(chan struct{})
	defer close(release)
	wrapLinkPrepare(t, func(sessionPrepareFunc) sessionPrepareFunc {
		// Ignores its context, like a stat on a hung mount.
		return func(context.Context, *hostServices, json.RawMessage) (json.RawMessage, error) {
			<-release
			return nil, nil
		}
	})
	assertLinkRefused(t, h, linkArguments("t1", "p1", "a.txt"), "link_timeout")
}

func TestSessionLinkOpenAnswerAfterTheBudgetIsRefused(t *testing.T) {
	f := newLinkFixture(t)
	h := linkHost(t, f)
	previous := sessionPrepareTimeout
	sessionPrepareTimeout = 50 * time.Millisecond
	t.Cleanup(func() { sessionPrepareTimeout = previous })
	wrapLinkPrepare(t, func(prepare sessionPrepareFunc) sessionPrepareFunc {
		return func(ctx context.Context, h *hostServices, arguments json.RawMessage) (json.RawMessage, error) {
			<-ctx.Done() // a check that treats the missed deadline as "could not ask" and carries on
			return prepare(context.Background(), h, arguments)
		}
	})
	assertLinkRefused(t, h, linkArguments("t1", "p1", "a.txt"), "link_timeout")
}

func TestSessionStreamSlowLinkDoesNotDelayOtherCommands(t *testing.T) {
	f := newLinkFixture(t)
	s := streamServer(t)
	h := s.host
	seedSession(t, h, paneCreateSnapshot())
	sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = replace(payload, '/work/p1', ?) WHERE id = 'p1'`, f.root)
	release := make(chan struct{})
	wrapLinkPrepare(t, func(prepare sessionPrepareFunc) sessionPrepareFunc {
		return func(ctx context.Context, h *hostServices, arguments json.RawMessage) (json.RawMessage, error) {
			<-release
			return prepare(ctx, h, arguments)
		}
	})
	c := dialStream(t, s)
	c.subscribe("s", nil)
	c.expect("session.snapshot")

	c.command("slow", "link.open", linkArguments("t1", "p1", "a.txt"))
	c.command("fast", "pane.rename", renameArguments("p2", "Quick"))
	if batch := c.expect("session.batch"); len(batch.Upserts.PaneTabs) != 1 || batch.Upserts.PaneTabs[0].ID != "p2" {
		t.Fatal(batch.raw)
	}
	fast := c.expect("service")
	if fast.Service.ID != "fast" || commandResult(t, fast).CommandID != "cmd-fast" {
		t.Fatal(fast.raw)
	}

	close(release)
	if batch := c.expect("session.batch"); len(batch.Upserts.PaneTabs) == 0 {
		t.Fatal(batch.raw)
	}
	slow := c.expect("service")
	created := commandResult(t, slow)
	if slow.Service.ID != "slow" || created.CommandID != "cmd-slow" || created.Created["outcome"] != "created" {
		t.Fatal(slow.raw)
	}
}
