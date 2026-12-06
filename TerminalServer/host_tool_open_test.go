package main

import (
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"ibudo-remote/hosttools"
	"ibudo-remote/sshclient"
)

// toolOpenHost is a host whose pane p1 (tab t1, started in the fixture's root)
// is a live terminal with a tool session.
func toolOpenHost(t *testing.T, f linkFixture) (*hostServices, *hosttools.Session) {
	t.Helper()
	h := paneCreateHost(t, true)
	sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = replace(payload, '/work/p1', ?) WHERE id = 'p1'`, f.root)
	session := &hosttools.Session{}
	h.owner.mu.Lock()
	h.owner.terminals["p1"] = &terminal{id: "p1", tools: session}
	h.owner.mu.Unlock()
	return h, session
}

func openLocal(h *hostServices, session *hosttools.Session, file, cwd string) string {
	return h.owner.openHostToolFile("p1", session, hosttools.Request{AbsoluteRemotePath: file, CWD: &cwd})
}

func toolOpenSSHRequest(file, cwd string) sshclient.ToolRequest {
	request := sshclient.ToolRequest{Method: sshclient.ToolOpenInIbudoMethod, CWD: &cwd, AbsoluteRemotePath: file}
	request.Address.RemoteCapabilitySessionID, request.Address.ConnectionGeneration = "session-1", linkSSHGeneration
	request.Address.PaneContentID = "ssh1-terminal"
	return request
}

func openSSH(h *hostServices, connection *sshConnection, file, cwd string) string {
	return h.owner.openSSHToolFile(connection, connection.helper, toolOpenSSHRequest(file, cwd))
}

func lastBatch(t *testing.T, h *hostServices, after uint64) sessionBatch {
	t.Helper()
	batches, err := h.sessionBatchesAfter(after)
	if err != nil || len(batches) != 1 {
		t.Fatalf("want one batch after %d, got %d: %v", after, len(batches), err)
	}
	return batches[0]
}

func TestToolOpenLocalCreatesOnePreviewAndOneBatch(t *testing.T) {
	f := newLinkFixture(t)
	h, session := toolOpenHost(t, f)
	pinSessionIDs(t, "N1")
	counter := h.sessionCounter

	if code := openLocal(h, session, filepath.Join(f.root, "a.txt"), f.root); code != "" {
		t.Fatal(code)
	}
	batch := lastBatch(t, h, counter)
	if len(batch.Upserts.PaneTabs) == 0 || batch.Reveal == nil || *batch.Reveal != (sessionReveal{PaneID: "N1", SourcePaneID: "p1"}) {
		t.Fatalf("batch %+v", batch)
	}
	if path, root := previewLocationOf(t, h, "N1"); path != filepath.Join(f.root, "a.txt") || root != f.root {
		t.Fatal(path, root)
	}
	if layout := storedLayout(t, h, "t1"); layout.slotHolding("N1") == nil || layout.slotHolding("N1").ID != "s1" {
		t.Fatal("the preview is not in the source pane's slot")
	}
}

func TestToolOpenLocalRules(t *testing.T) {
	f := newLinkFixture(t)
	outsideReal := filepath.Join(f.outside, "real.txt")
	for _, tc := range []struct {
		name, file string
		code       string
		path, root string
	}{
		{name: "plain file", file: filepath.Join(f.root, "a.txt"), path: filepath.Join(f.root, "a.txt"), root: f.root},
		{name: "link leaving the root opens its target", file: filepath.Join(f.root, "escaping"), path: outsideReal, root: f.outside},
		{name: "folder", file: filepath.Join(f.root, "folder"), code: "link_is_directory"},
		{name: "missing path still opens", file: filepath.Join(f.root, "unsaved.txt"), path: filepath.Join(f.root, "unsaved.txt"), root: f.root},
		{name: "dangling link still opens", file: filepath.Join(f.root, "dangling"), path: filepath.Join(f.root, "dangling"), root: f.root},
		{name: "link loop", file: filepath.Join(f.root, "loop"), code: "link_loop"},
		{name: "relative path", file: "a.txt", code: "invalid_request"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h, session := toolOpenHost(t, f)
			pinSessionIDs(t, "N1")
			before, counter := sessionRead(t, h), h.sessionCounter
			code := openLocal(h, session, tc.file, f.root)
			if code != tc.code {
				t.Fatalf("got %q, want %q", code, tc.code)
			}
			if code != "" {
				if !reflect.DeepEqual(sessionRead(t, h).Snapshot, before.Snapshot) || h.sessionCounter != counter {
					t.Fatal("a refusal wrote")
				}
				return
			}
			if path, root := previewLocationOf(t, h, "N1"); path != tc.path || root != tc.root {
				t.Fatalf("preview at %q rooted at %q, want %q rooted at %q", path, root, tc.path, tc.root)
			}
		})
	}
}

func TestToolOpenLocalRefusesASourceThatChangedDuringTheCheck(t *testing.T) {
	f := newLinkFixture(t)
	for _, tc := range []struct {
		name   string
		change func(*hostServices)
		code   string
	}{
		{"moved", func(h *hostServices) {
			sessionSQL(t, h, `UPDATE session_pane_tabs SET workspace_tab_id = 't3' WHERE id = 'p1'`)
		}, "stale_tool_context"},
		{"exited", func(h *hostServices) {
			h.owner.mu.Lock()
			defer h.owner.mu.Unlock()
			terminal := h.owner.terminals["p1"]
			terminal.mu.Lock()
			terminal.exited = true
			terminal.mu.Unlock()
		}, "stale_tool_identity"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h, session := toolOpenHost(t, f)
			counter := h.sessionCounter
			toolOpenChecked = func() { tc.change(h) }
			t.Cleanup(func() { toolOpenChecked = func() {} })
			if code := openLocal(h, session, filepath.Join(f.root, "a.txt"), f.root); code != tc.code {
				t.Fatalf("got %q, want %q", code, tc.code)
			}
			if h.sessionCounter != counter {
				t.Fatal("a refused open wrote")
			}
		})
	}
}

// The plugin stops waiting for its helper after a few seconds. An open that is
// still waiting behind another session write by then must not land afterwards.
func TestToolOpenThatOutlivesItsBudgetWritesNothing(t *testing.T) {
	f := newLinkFixture(t)
	budget := toolOpenBudget
	toolOpenBudget = 200 * time.Millisecond
	t.Cleanup(func() { toolOpenBudget = budget })
	late := toolOpenBudget + 100*time.Millisecond
	open := func(h *hostServices, session *hosttools.Session) string {
		return openLocal(h, session, filepath.Join(f.root, "a.txt"), f.root)
	}
	for _, tc := range []struct {
		name string
		open func(*hostServices, *hosttools.Session) string
	}{
		{"before the check", func(h *hostServices, session *hosttools.Session) string {
			h.sessionMu.Lock()
			done := make(chan string, 1)
			go func() { done <- open(h, session) }()
			time.Sleep(late)
			h.sessionMu.Unlock()
			return <-done
		}},
		{"between the check and the write", func(h *hostServices, session *hosttools.Session) string {
			toolOpenChecked = func() { time.Sleep(late) }
			t.Cleanup(func() { toolOpenChecked = func() {} })
			return open(h, session)
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h, session := toolOpenHost(t, f)
			counter := h.sessionCounter
			if code := tc.open(h, session); code != "link_timeout" {
				t.Fatalf("got %q, want link_timeout", code)
			}
			if h.sessionCounter != counter {
				t.Fatal("a timed-out open wrote")
			}
		})
	}
}

func TestToolOpenStreamsOneBatchToEverySubscriberAndReusesWithAReveal(t *testing.T) {
	f := newLinkFixture(t)
	h, session := toolOpenHost(t, f)
	pinSessionIDs(t, "N1")
	first, second := dialStream(t, h.owner), dialStream(t, h.owner)
	for _, c := range []*streamClient{first, second} {
		c.subscribe("t-1", nil)
		c.expect("session.snapshot")
	}
	counter := h.sessionCounter
	file := filepath.Join(f.root, "a.txt")
	reveal := &sessionReveal{PaneID: "N1", SourcePaneID: "p1"}

	if code := openLocal(h, session, file, f.root); code != "" {
		t.Fatal(code)
	}
	for _, c := range []*streamClient{first, second} {
		batch := c.expect("session.batch")
		if batch.Sequence != counter+1 || !reflect.DeepEqual(batch.Reveal, reveal) || len(batch.Upserts.PaneTabs) == 0 {
			t.Fatal(batch.raw)
		}
	}

	// The same file again is a reuse: no rows, and the pane still comes forward.
	if code := openLocal(h, session, file, f.root); code != "" {
		t.Fatal(code)
	}
	for _, c := range []*streamClient{first, second} {
		batch := c.expect("session.batch")
		if batch.Sequence != counter+2 || !reflect.DeepEqual(batch.Reveal, reveal) ||
			!strings.Contains(batch.raw, `"upserts":{"windows":[],"workspaces":[],"workspaceTabs":[],"paneTabs":[],"layoutSnapshots":[]},"deletes":[]`) {
			t.Fatal(batch.raw)
		}
	}
	previews := 0
	for _, pane := range sessionRead(t, h).Snapshot.PaneTabs {
		if pane.Kind == "filePreview" {
			previews++
		}
	}
	if previews != 1 {
		t.Fatalf("%d previews", previews)
	}

	// A resume replays both batches without their reveal: they are old news.
	replay := dialStream(t, h.owner)
	if ack := replay.subscribe("r-1", &counter); ack.mode() != "resume" {
		t.Fatal(ack.raw)
	}
	for sequence := counter + 1; sequence <= counter+2; sequence++ {
		if batch := replay.expect("session.batch"); batch.Sequence != sequence || batch.Reveal != nil || strings.Contains(batch.raw, "reveal") {
			t.Fatal(batch.raw)
		}
	}
}

func TestToolOpenSSH(t *testing.T) {
	f := newLinkFixture(t)
	outsideReal := filepath.Join(f.outside, "real.txt")
	for _, tc := range []struct {
		name, file string
		code       string
		path, root string
	}{
		{name: "plain file", file: filepath.Join(f.root, "a.txt"), path: filepath.Join(f.root, "a.txt"), root: f.root},
		{name: "link leaving the root opens its target", file: filepath.Join(f.root, "escaping"), path: outsideReal, root: f.outside},
		{name: "folder", file: filepath.Join(f.root, "folder"), code: "link_is_directory"},
		{name: "missing path still opens", file: filepath.Join(f.root, "unsaved.txt"), path: filepath.Join(f.root, "unsaved.txt"), root: f.root},
		{name: "dangling link still opens", file: filepath.Join(f.root, "dangling"), path: filepath.Join(f.root, "dangling"), root: f.root},
		{name: "link loop", file: filepath.Join(f.root, "loop"), code: "link_loop"},
		{name: "fifo", file: filepath.Join(f.root, "pipe"), code: "link_not_regular"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h, connection := sshLinkHost(t, f.root)
			pinSessionIDs(t, "N1")
			before, counter := sessionRead(t, h), h.sessionCounter
			code := openSSH(h, connection, tc.file, f.root)
			if code != tc.code {
				t.Fatalf("got %q, want %q", code, tc.code)
			}
			if code != "" {
				if !reflect.DeepEqual(sessionRead(t, h).Snapshot, before.Snapshot) || h.sessionCounter != counter {
					t.Fatal("a refusal wrote")
				}
				return
			}
			if batch := lastBatch(t, h, counter); batch.Reveal == nil || *batch.Reveal != (sessionReveal{PaneID: "N1", SourcePaneID: "ssh1"}) {
				t.Fatalf("batch %+v", batch)
			}
			if path, root, source := remotePreviewOf(t, h, "N1"); path != tc.path || root != tc.root || source != "ssh1" {
				t.Fatalf("preview at %q rooted at %q from %q, want %q rooted at %q", path, root, source, tc.path, tc.root)
			}
		})
	}
}

func TestToolOpenSSHReusesAPreviewWithAReveal(t *testing.T) {
	f := newLinkFixture(t)
	h, connection := sshLinkHost(t, f.root)
	pinSessionIDs(t, "N1")
	file := filepath.Join(f.root, "a.txt")
	if code := openSSH(h, connection, file, f.root); code != "" {
		t.Fatal(code)
	}
	counter := h.sessionCounter
	if code := openSSH(h, connection, file, f.root); code != "" {
		t.Fatal(code)
	}
	batch := lastBatch(t, h, counter)
	if batch.Reveal == nil || *batch.Reveal != (sessionReveal{PaneID: "N1", SourcePaneID: "ssh1"}) || len(batch.Upserts.PaneTabs) != 0 {
		t.Fatalf("batch %+v", batch)
	}
}

func TestToolOpenSSHRefusesASourceThatChangedDuringTheCheck(t *testing.T) {
	f := newLinkFixture(t)
	for _, tc := range []struct {
		name   string
		change func(*hostServices, *sshConnection)
		code   string
	}{
		{"moved", func(h *hostServices, _ *sshConnection) {
			sessionSQL(t, h, `UPDATE session_pane_tabs SET workspace_tab_id = 't3' WHERE id = 'ssh1'`)
		}, "stale_tool_context"},
		{"rebound to another connection", func(h *hostServices, _ *sshConnection) {
			sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = replace(payload, ?, ?) WHERE id = 'ssh1'`,
				linkSSHGeneration, strings.Replace(linkSSHGeneration, "A", "B", 1))
		}, "stale_tool_context"},
		{"helper session replaced", func(h *hostServices, c *sshConnection) {
			c.setHelper(h.owner, func(helper *sshHelperSnapshot) { helper.SessionID = "session-2" })
		}, "stale_tool_identity"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h, connection := sshLinkHost(t, f.root)
			counter := h.sessionCounter
			toolOpenChecked = func() { tc.change(h, connection) }
			t.Cleanup(func() { toolOpenChecked = func() {} })
			if code := openSSH(h, connection, filepath.Join(f.root, "a.txt"), f.root); code != tc.code {
				t.Fatalf("got %q, want %q", code, tc.code)
			}
			if h.sessionCounter != counter {
				t.Fatal("a refused open wrote")
			}
		})
	}
}
