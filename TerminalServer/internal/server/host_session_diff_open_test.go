package server

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"ibudo-remote/gitrepository"

	"ibudo-terminal-server/internal/git"
)

// The contexts in testdata/diff are what the app encodes; DiffPaneContextWireSwiftPMTests
// fails when they stop being so. t1 is a local tab with panes p1 p2 p3, t2 an SSH tab.

func diffFixture(t *testing.T, name string) map[string]any {
	t.Helper()
	data, err := os.ReadFile(filepath.Join("../../testdata", "diff", name+".json"))
	if err != nil {
		t.Fatal(err)
	}
	var diff map[string]any
	if err := json.Unmarshal(data, &diff); err != nil {
		t.Fatal(err)
	}
	return diff
}

// diffArguments omits sourcePaneID when it is empty.
func diffArguments(t *testing.T, tab, source string, diff any) string {
	t.Helper()
	arguments := map[string]any{"workspaceTabID": tab, "diff": diff}
	if source != "" {
		arguments["sourcePaneID"] = source
	}
	data, err := json.Marshal(arguments)
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

func withDiff(diff map[string]any, changes map[string]any) map[string]any {
	next := map[string]any{}
	for key, value := range diff {
		next[key] = value
	}
	for key, value := range changes {
		if value == nil {
			delete(next, key)
		} else {
			next[key] = value
		}
	}
	return next
}

func diffPayload(t *testing.T, id, tab, title string, diff map[string]any) string {
	t.Helper()
	context, err := encodeJSON(diff)
	if err != nil {
		t.Fatal(err)
	}
	return fmt.Sprintf(`{"createdAt":"1970-01-01T00:00:00Z","diffContext":%s,"generatedTitle":%q,"kind":"diff","paneContentID":%q,`+
		`"sanitizedEnvironmentOverrides":{},"updatedAt":"1970-01-01T00:00:00Z","version":1,"workspaceTabID":%q}`, context, title, id, tab)
}

// diffFakeGit answers the stash lookup for one repository root. It records the
// refs it resolved and whether a session lock was held while it ran.
type diffFakeGit struct {
	h       *hostServices
	root    string
	stashes map[string]string // ref -> commit id
	// block makes a git call wait for its context, as a hung repository does.
	block bool

	mu       sync.Mutex
	resolved []string
	lockHeld bool
}

func (f *diffFakeGit) ValidateBinding(string, string) bool { return true }
func (f *diffFakeGit) Close()                              {}

func (f *diffFakeGit) Execute(ctx context.Context, request gitrepository.Request, _ *os.File, emit func(gitrepository.Event) error) gitrepository.Result {
	f.mu.Lock()
	defer f.mu.Unlock()
	if !f.h.sessionMu.TryLock() {
		f.lockHeld = true
	} else {
		f.h.sessionMu.Unlock()
	}
	if f.h.owner != nil {
		if !f.h.owner.mu.TryLock() {
			f.lockHeld = true
		} else {
			f.h.owner.mu.Unlock()
		}
	}
	if f.block {
		<-ctx.Done()
		return gitrepository.Result{ExitCode: 1, Cancelled: true}
	}
	switch request.Method {
	case "git.discover":
		return gitrepository.Result{Repositories: []gitrepository.Repository{{Root: f.root, Token: "token"}}}
	case "git.run":
		if request.Root != f.root || request.Repository != "token" || len(request.Arguments) != 3 ||
			request.Arguments[0] != "rev-parse" || request.Arguments[1] != "--verify" || request.StdoutLimit != 128 || request.TimeoutMS != 5000 {
			return gitrepository.Result{ExitCode: 126, Code: "invalid_request"}
		}
		ref := request.Arguments[2][:len(request.Arguments[2])-len("^{commit}")]
		f.resolved = append(f.resolved, ref)
		id, ok := f.stashes[ref]
		if !ok {
			return gitrepository.Result{ExitCode: 128, DidStart: true}
		}
		_ = emit(gitrepository.Event{Kind: "stdout", Data: []byte(id + "\n")})
		return gitrepository.Result{DidStart: true}
	}
	return gitrepository.Result{ExitCode: 126, Code: "invalid_request"}
}

func (f *diffFakeGit) calls() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.Clone(f.resolved)
}

const diffStashObject = "abababababababababababababababababababab"

func diffHost(t *testing.T, stashes map[string]string) (*hostServices, *diffFakeGit) {
	t.Helper()
	h := paneCreateHost(t, false)
	fake := &diffFakeGit{h: h, root: "/work", stashes: stashes}
	h.git = &git.Service{Executor: fake}
	return h, fake
}

// diffSSHHost has the SSH pane ssh1 of tab t2 bound to a connection whose git
// service is the fake.
func diffSSHHost(t *testing.T, stashes map[string]string) (*hostServices, *diffFakeGit, *sshConnection) {
	t.Helper()
	h := paneCreateHost(t, true)
	resource := sshConnectionResource{ConnectionID: linkSSHConnectionID, Generation: linkSSHGeneration, TerminalID: "ssh1-terminal"}
	encoded, _ := json.Marshal(resource)
	sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = replace(payload, '"sshTerminalContext":{', '"sshTerminalContext":{"serverResource":`+string(encoded)+`,') WHERE id = 'ssh1'`)
	fake := &diffFakeGit{h: h, root: "/srv/app", stashes: stashes}
	connection := &sshConnection{
		snapshot: &sshConnectionSnapshot{Resource: resource, State: sshConnected, PaneID: "ssh1", Helper: &sshHelperSnapshot{State: "ready", SessionID: "session-1"}},
		git:      &git.Service{Executor: fake},
	}
	h.owner.mu.Lock()
	if h.owner.sshConnections == nil {
		h.owner.sshConnections = map[string]*sshConnection{}
	}
	h.owner.sshConnections[linkSSHConnectionID] = connection
	h.owner.mu.Unlock()
	// The owner's own git must not answer for an SSH repository.
	h.git = &git.Service{Executor: &diffFakeGit{h: h, root: "/work"}}
	return h, fake, connection
}

func openDiff(h *hostServices, id, arguments string) (sessionCommandReply, string) {
	return runCommand(h, id, "diff.open", arguments)
}

func storedDiffOf(t *testing.T, h *hostServices, paneID string) map[string]any {
	t.Helper()
	var payload struct {
		DiffContext map[string]any `json:"diffContext"`
	}
	if err := json.Unmarshal([]byte(paneRowByID(t, h, paneID).Payload), &payload); err != nil {
		t.Fatal(err)
	}
	return payload.DiffContext
}

func TestSessionDiffOpenCreatesTheRowForEachSource(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, fixture, source string
		slotID                string
		positions             map[string]int
		upserted              []string
	}{
		{"uncommitted in the first slot", "uncommitted", "p1", "s1", map[string]int{"p1": 0, "N1": 1, "p2": 2, "p3": 3}, []string{"N1", "p2", "p3"}},
		{"commit in the sender's slot", "commit", "p3", "s2", map[string]int{"p1": 0, "p2": 1, "p3": 2, "N1": 3}, []string{"N1"}},
		{"stash", "stash", "p2", "s2", map[string]int{"p1": 0, "p2": 1, "p3": 2, "N1": 3}, []string{"N1"}},
		{"branch", "branch", "p1", "s1", map[string]int{"p1": 0, "N1": 1, "p2": 2, "p3": 3}, []string{"N1", "p2", "p3"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h, _ := diffHost(t, map[string]string{"stash@{0}": diffStashObject})
			before := sessionRead(t, h)
			counter := h.sessionCounter
			pinSessionIDs(t, h, "N1")
			diff := diffFixture(t, tc.fixture)
			reply, code := openDiff(h, "c1", diffArguments(t, "t1", tc.source, diff))
			if code != "" {
				t.Fatal(code)
			}
			if want := (map[string]string{"paneID": "N1", "slotID": tc.slotID, "outcome": "created"}); !reflect.DeepEqual(reply.Created, want) {
				t.Fatal(reply.Created)
			}

			batch := lastBatch(t, h, counter)
			var upserted []string
			for _, pane := range batch.Upserts.PaneTabs {
				upserted = append(upserted, pane.ID)
			}
			slices.Sort(upserted)
			if !slices.Equal(upserted, tc.upserted) || len(batch.Deletes) != 0 || len(batch.Upserts.LayoutSnapshots) != 1 ||
				len(batch.Upserts.WorkspaceTabs)+len(batch.Upserts.Workspaces)+len(batch.Upserts.Windows) != 0 || batch.Reveal != nil {
				t.Fatal(batch)
			}
			if changed, _ := diffSessionSnapshots(before.Snapshot, sessionRead(t, h).Snapshot); len(changed.PaneTabs) != len(batch.Upserts.PaneTabs) {
				t.Fatal("the batch does not match the stored rows", changed)
			}
			row := paneRowByID(t, h, "N1")
			if row.Kind != "diff" || row.Payload != diffPayload(t, "N1", "t1", "Diff 4", diff) {
				t.Fatal(row.Kind, row.Payload)
			}
			if got := tabPositions(t, h, "t1"); !reflect.DeepEqual(got, tc.positions) {
				t.Fatal(got)
			}
			if got := storedLayout(t, h, "t1"); got.SlotHolding("N1") == nil || got.SlotHolding("N1").ID != tc.slotID {
				t.Fatal("the pane is not in the sender's slot", got)
			}
		})
	}
}

func TestSessionDiffOpenAfterTheSenderWhenPublished(t *testing.T) {
	t.Parallel()
	h, _ := diffHost(t, nil)
	setTerminalPolicy(t, h, afterCurrentPolicy)
	counter := h.sessionCounter
	pinSessionIDs(t, h, "N1")
	reply, code := openDiff(h, "c1", diffArguments(t, "t1", "p2", diffFixture(t, "commit")))
	if code != "" {
		t.Fatal(code)
	}
	if want := (map[string]string{"paneID": "N1", "slotID": "s2", "outcome": "created"}); !reflect.DeepEqual(reply.Created, want) {
		t.Fatal(reply.Created)
	}
	var upserted []string
	for _, pane := range lastBatch(t, h, counter).Upserts.PaneTabs {
		upserted = append(upserted, pane.ID)
	}
	slices.Sort(upserted)
	if !slices.Equal(upserted, []string{"N1", "p3"}) {
		t.Fatal(upserted)
	}
	if got, want := tabPositions(t, h, "t1"), (map[string]int{"p1": 0, "p2": 1, "N1": 2, "p3": 3}); !reflect.DeepEqual(got, want) {
		t.Fatal(got)
	}
	stored := storedLayout(t, h, "t1")
	if got := stored.SlotHolding("N1"); got == nil || !slices.Equal(got.ContentIDs, []string{"p2", "N1", "p3"}) {
		t.Fatal("the pane is not right after the sender", got)
	}
}

func TestSessionDiffOpenStoresTheContextAsGiven(t *testing.T) {
	t.Parallel()
	h, _ := diffHost(t, nil)
	diff := withDiff(diffFixture(t, "uncommitted"), map[string]any{
		"futureKey":            map[string]any{"list": []any{"one", "two"}},
		"fileRailState":        map[string]any{"isVisible": true, "filterText": "go"},
		"rendererRestoreState": map[string]any{"values": map[string]any{"scroll": "40"}},
	})
	pinSessionIDs(t, h, "N1")
	if _, code := openDiff(h, "c1", diffArguments(t, "t1", "p1", diff)); code != "" {
		t.Fatal(code)
	}
	if got := storedDiffOf(t, h, "N1"); !reflect.DeepEqual(got, diff) {
		t.Fatalf("got %v\nwant %v", got, diff)
	}
}

func TestSessionDiffOpenWithoutASenderPaneUsesTheContextSource(t *testing.T) {
	t.Parallel()
	h, _ := diffHost(t, nil)
	pinSessionIDs(t, h, "N1")
	// The context names p1, which sits in s1.
	reply, code := openDiff(h, "c1", diffArguments(t, "t1", "", diffFixture(t, "uncommitted")))
	if code != "" || reply.Created["slotID"] != "s1" {
		t.Fatal(reply, code)
	}
}

func TestSessionDiffOpenRefusals(t *testing.T) {
	t.Parallel()
	uncommitted := diffFixture(t, "uncommitted")
	stash := diffFixture(t, "stash")
	sshStash := diffFixture(t, "stash-ssh")
	captured := func(source map[string]any) map[string]any { return map[string]any{"capturedSource": source} }
	for _, tc := range []struct {
		name, tab, source string
		diff              any
		code              string
	}{
		{"diff is a string", "t1", "p1", "x", "invalid_diff"},
		{"another tab in the context", "t1", "p1", withDiff(uncommitted, map[string]any{"sourceWorkspaceTabID": "t2"}), "invalid_diff"},
		{"another workspace", "t1", "p1", withDiff(uncommitted, map[string]any{"sourceWorkspaceID": "other"}), "invalid_diff"},
		{"no repository identity", "t1", "p1", withDiff(uncommitted, map[string]any{"repositoryID": nil}), "invalid_diff"},
		{"relative root", "t1", "p1", withDiff(uncommitted, map[string]any{"repoRoot": "work"}), "invalid_diff"},
		{"no captured source", "t1", "p1", withDiff(uncommitted, map[string]any{"capturedSource": nil}), "invalid_diff"},
		{"unknown kind", "t1", "p1", withDiff(uncommitted, captured(map[string]any{"kind": "tag"})), "invalid_diff"},
		{"commit without an object", "t1", "p1", withDiff(uncommitted, captured(map[string]any{"kind": "commit"})), "invalid_diff"},
		{"stash with a padded index", "t1", "p1", withDiff(stash, captured(map[string]any{"kind": "stash", "ref": "stash@{01}", "objectID": diffStashObject})), "invalid_diff"},
		{"stash with a short object", "t1", "p1", withDiff(stash, captured(map[string]any{"kind": "stash", "ref": "stash@{0}", "objectID": "abab"})), "invalid_diff"},
		{"ssh stash from a terminal pane", "t1", "p1", withDiff(sshStash, map[string]any{"sourceWorkspaceTabID": "t1", "sourcePaneContentID": "p1"}), "invalid_diff"},
		{"ssh stash from a pane that is gone", "t2", "ssh1", withDiff(sshStash, map[string]any{"sourcePaneContentID": "gone"}), "invalid_diff"},
		{"ssh stash from another tab's pane", "t2", "ssh1", withDiff(sshStash, map[string]any{"sourcePaneContentID": "ssh2"}), "invalid_diff"},
		{"unknown tab", "nope", "p1", withDiff(uncommitted, map[string]any{"sourceWorkspaceTabID": "nope"}), "tab_not_found"},
		{"sender pane gone", "t1", "gone", uncommitted, "source_pane_not_found"},
		{"sender pane in another tab", "t1", "t2term", uncommitted, "source_pane_not_in_tab"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h, fake, _ := diffSSHHost(t, map[string]string{"stash@{0}": diffStashObject})
			counter := h.sessionCounter
			_, code := openDiff(h, "c1", diffArguments(t, tc.tab, tc.source, tc.diff))
			if code != tc.code {
				t.Fatalf("got %q, want %q", code, tc.code)
			}
			if h.sessionCounter != counter || len(sessionRead(t, h).Snapshot.PaneTabs) != len(paneCreateSnapshot().PaneTabs) {
				t.Fatal("a refusal wrote")
			}
			if _, ok := h.sessionReceipts.byID["c1"]; ok {
				t.Fatal("a refusal left a receipt")
			}
			if len(fake.calls()) != 0 {
				t.Fatal("a refused request reached git")
			}
		})
	}
}

func TestSessionDiffOpenRefusesBadArguments(t *testing.T) {
	t.Parallel()
	h, _ := diffHost(t, nil)
	diff := string(mustJSON(t, diffFixture(t, "uncommitted")))
	for name, tc := range map[string]struct{ arguments, code string }{
		"no tab":        {`{"diff":` + diff + `}`, "invalid_request"},
		"unknown key":   {`{"workspaceTabID":"t1","diff":` + diff + `,"extra":1}`, "invalid_request"},
		"not an object": {`[]`, "invalid_request"},
		"no diff":       {`{"workspaceTabID":"t1"}`, "invalid_diff"},
	} {
		if _, code := openDiff(h, "c-"+name, tc.arguments); code != tc.code {
			t.Fatal(name, code)
		}
	}
}

func TestSessionDiffOpenReusesByKey(t *testing.T) {
	t.Parallel()
	h, _ := diffHost(t, map[string]string{"stash@{0}": diffStashObject, "stash@{2}": diffStashObject})
	first := withDiff(diffFixture(t, "stash"), map[string]any{
		"selectedFile":  "a.go",
		"fileRailState": map[string]any{"isVisible": true, "filterText": "go"},
	})
	pinSessionIDs(t, h, "N1")
	created, code := openDiff(h, "c1", diffArguments(t, "t1", "p1", first))
	if code != "" || created.Created["outcome"] != "created" {
		t.Fatal(created, code)
	}
	counter := h.sessionCounter

	// The same stash after it moved down the list, another file, and the app's
	// default view state: only the file and the captured source change.
	second := withDiff(diffFixture(t, "stash"), map[string]any{
		"selectedFile":   "b.go",
		"capturedSource": map[string]any{"kind": "stash", "ref": "stash@{2}", "objectID": diffStashObject},
	})
	reply, code := openDiff(h, "c2", diffArguments(t, "t1", "p3", second))
	if code != "" {
		t.Fatal(code)
	}
	if want := (map[string]string{"paneID": "N1", "slotID": "s1", "outcome": "reused"}); !reflect.DeepEqual(reply.Created, want) {
		t.Fatal(reply.Created)
	}
	batch := lastBatch(t, h, counter)
	if len(batch.Upserts.PaneTabs) != 1 || batch.Upserts.PaneTabs[0].ID != "N1" || len(batch.Upserts.LayoutSnapshots) != 0 || len(batch.Deletes) != 0 {
		t.Fatal(batch)
	}
	want := withDiff(first, map[string]any{
		"selectedFile":   "b.go",
		"capturedSource": map[string]any{"kind": "stash", "ref": "stash@{2}", "objectID": diffStashObject},
	})
	if got := storedDiffOf(t, h, "N1"); !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v\nwant %v", got, want)
	}
	if got := len(tabPositions(t, h, "t1")); got != 4 {
		t.Fatal("a reuse added a pane", got)
	}

	// Without a file the pane keeps its own.
	third := withDiff(diffFixture(t, "stash"), map[string]any{"selectedFile": nil})
	if _, code := openDiff(h, "c3", diffArguments(t, "t1", "p1", third)); code != "" {
		t.Fatal(code)
	}
	if got := storedDiffOf(t, h, "N1")["selectedFile"]; got != "b.go" {
		t.Fatal(got)
	}
}

func TestSessionDiffOpenUnchangedReuseWritesNothing(t *testing.T) {
	t.Parallel()
	h, _ := diffHost(t, nil)
	diff := diffFixture(t, "uncommitted")
	pinSessionIDs(t, h, "N1")
	if _, code := openDiff(h, "c1", diffArguments(t, "t1", "p1", diff)); code != "" {
		t.Fatal(code)
	}
	before, counter := sessionRead(t, h), h.sessionCounter
	reply, code := openDiff(h, "c2", diffArguments(t, "t1", "p1", diff))
	if code != "" || reply.Created["paneID"] != "N1" || reply.Created["outcome"] != "reused" {
		t.Fatal(reply, code)
	}
	if h.sessionCounter != counter || !reflect.DeepEqual(sessionRead(t, h).Snapshot, before.Snapshot) {
		t.Fatal("an unchanged reuse wrote")
	}
	if _, ok := h.sessionReceipts.byID["c2"]; !ok {
		t.Fatal("no receipt")
	}
}

// A pane saved before IBD-357 calls the uncommitted diff "working_tree" and carries a mode.
func TestSessionDiffOpenReusesALegacyUncommittedPane(t *testing.T) {
	t.Parallel()
	h, _ := diffHost(t, nil)
	diff := diffFixture(t, "uncommitted")
	pinSessionIDs(t, h, "N1")
	if _, code := openDiff(h, "c1", diffArguments(t, "t1", "p1", diff)); code != "" {
		t.Fatal(code)
	}
	sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = replace(payload, '"capturedSource":{"kind":"uncommitted"}', '"capturedSource":{"kind":"working_tree","mode":"unstaged"}') WHERE id = 'N1'`)
	if !strings.Contains(paneRowByID(t, h, "N1").Payload, "working_tree") {
		t.Fatal("the fixture row was not rewritten")
	}
	reply, code := openDiff(h, "c2", diffArguments(t, "t1", "p1", diff))
	if code != "" || reply.Created["paneID"] != "N1" || reply.Created["outcome"] != "reused" {
		t.Fatal(reply, code)
	}
}

func TestSessionDiffOpenDoesNotReuseAnotherPane(t *testing.T) {
	t.Parallel()
	uncommitted := diffFixture(t, "uncommitted")
	for _, tc := range []struct {
		name, existing, tab, source string
		diff                        map[string]any
	}{
		{"another tab", "uncommitted", "t2", "t2term", withDiff(uncommitted, map[string]any{"sourceWorkspaceTabID": "t2", "sourcePaneContentID": "t2term"})},
		{"another repository", "uncommitted", "t1", "p1", withDiff(uncommitted, map[string]any{
			"repoRoot":     "/other",
			"repositoryID": map[string]any{"endpoint": map[string]any{"local": map[string]any{}}, "root": "/other"},
		})},
		{"another endpoint", "uncommitted", "t1", "p1", withDiff(uncommitted, map[string]any{
			"repositoryID": diffFixture(t, "stash-ssh")["repositoryID"],
		})},
		{"another kind", "uncommitted", "t1", "p1", withDiff(uncommitted, map[string]any{"capturedSource": diffFixture(t, "commit")["capturedSource"]})},
		{"another commit", "commit", "t1", "p1", withDiff(diffFixture(t, "commit"), map[string]any{
			"capturedSource": map[string]any{"kind": "commit", "objectID": "2222222222222222222222222222222222222222"},
		})},
		{"another branch", "branch", "t1", "p1", withDiff(diffFixture(t, "branch"), map[string]any{
			"capturedSource": map[string]any{"kind": "branch", "base": "refs/heads/other"},
		})},
		{"another stash", "stash", "t1", "p1", withDiff(diffFixture(t, "stash"), map[string]any{
			"capturedSource": map[string]any{"kind": "stash", "ref": "stash@{1}", "objectID": "cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd"},
		})},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h, _ := diffHost(t, map[string]string{"stash@{0}": diffStashObject, "stash@{1}": "cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd"})
			pinSessionIDs(t, h, "N1", "N2")
			if _, code := openDiff(h, "c1", diffArguments(t, "t1", "p1", diffFixture(t, tc.existing))); code != "" {
				t.Fatal(code)
			}
			reply, code := openDiff(h, "c2", diffArguments(t, tc.tab, tc.source, tc.diff))
			if code != "" || reply.Created["outcome"] != "created" || reply.Created["paneID"] != "N2" {
				t.Fatal(reply, code)
			}
		})
	}
}

func TestSessionDiffOpenResolvesAStash(t *testing.T) {
	t.Parallel()
	stash := diffFixture(t, "stash")
	for _, tc := range []struct {
		name    string
		stashes map[string]string
		code    string
	}{
		{"match", map[string]string{"stash@{0}": diffStashObject}, ""},
		{"reordered", map[string]string{"stash@{0}": "cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd"}, "stash_not_found"},
		{"gone", map[string]string{}, "stash_not_found"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h, fake := diffHost(t, tc.stashes)
			counter := h.sessionCounter
			pinSessionIDs(t, h, "N1")
			_, code := openDiff(h, "c1", diffArguments(t, "t1", "p1", stash))
			if code != tc.code {
				t.Fatalf("got %q, want %q", code, tc.code)
			}
			if !slices.Equal(fake.calls(), []string{"stash@{0}"}) {
				t.Fatal(fake.calls())
			}
			if fake.lockHeld {
				t.Fatal("a session lock was held during the git call")
			}
			if wrote := h.sessionCounter != counter; wrote != (tc.code == "") {
				t.Fatal("wrote", wrote)
			}
			if _, ok := h.sessionReceipts.byID["c1"]; ok != (tc.code == "") {
				t.Fatal("receipt", ok)
			}
		})
	}
}

func TestSessionDiffOpenOtherSourcesDoNotReachGit(t *testing.T) {
	t.Parallel()
	h, fake := diffHost(t, nil)
	for i, name := range []string{"uncommitted", "commit", "branch"} {
		if _, code := openDiff(h, fmt.Sprint("c", i), diffArguments(t, "t1", "p1", diffFixture(t, name))); code != "" {
			t.Fatal(name, code)
		}
	}
	if len(fake.calls()) != 0 {
		t.Fatal(fake.calls())
	}
}

func TestSessionDiffOpenStashRetryReturnsTheReceipt(t *testing.T) {
	t.Parallel()
	h, fake := diffHost(t, map[string]string{"stash@{0}": diffStashObject})
	arguments := diffArguments(t, "t1", "p1", diffFixture(t, "stash"))
	pinSessionIDs(t, h, "N1")
	first, code := openDiff(h, "c1", arguments)
	if code != "" {
		t.Fatal(code)
	}
	// The stash is gone by the retry; the receipt answers without asking again.
	fake.stashes = map[string]string{}
	again, code := openDiff(h, "c1", arguments)
	if code != "" || !reflect.DeepEqual(again, first) || len(fake.calls()) != 1 {
		t.Fatal(again, code, fake.calls())
	}
}

func TestSessionDiffOpenStashTimesOut(t *testing.T) {
	h, fake := diffHost(t, map[string]string{"stash@{0}": diffStashObject})
	fake.block = true
	previous := sessionPrepareTimeout
	sessionPrepareTimeout = 50 * time.Millisecond
	t.Cleanup(func() { sessionPrepareTimeout = previous })
	counter := h.sessionCounter
	if _, code := openDiff(h, "c1", diffArguments(t, "t1", "p1", diffFixture(t, "stash"))); code != "git_timeout" {
		t.Fatal(code)
	}
	if h.sessionCounter != counter {
		t.Fatal("a timeout wrote")
	}
}

func TestSessionDiffOpenResolvesAnSSHStashThroughTheConnection(t *testing.T) {
	t.Parallel()
	sshStash := diffFixture(t, "stash-ssh")
	t.Run("match", func(t *testing.T) {
		h, fake, _ := diffSSHHost(t, map[string]string{"stash@{1}": diffStashObject})
		pinSessionIDs(t, h, "N1")
		reply, code := openDiff(h, "c1", diffArguments(t, "t2", "ssh1", sshStash))
		if code != "" || reply.Created["slotID"] != "s1" {
			t.Fatal(reply, code)
		}
		if !slices.Equal(fake.calls(), []string{"stash@{1}"}) || fake.lockHeld {
			t.Fatal(fake.calls(), fake.lockHeld)
		}
		if row := paneRowByID(t, h, "N1"); row.Payload != diffPayload(t, "N1", "t2", "Diff 3", sshStash) {
			t.Fatal(row.Payload)
		}
	})
	t.Run("mismatch", func(t *testing.T) {
		h, _, _ := diffSSHHost(t, map[string]string{"stash@{1}": "cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd"})
		if _, code := openDiff(h, "c1", diffArguments(t, "t2", "ssh1", sshStash)); code != "stash_not_found" {
			t.Fatal(code)
		}
	})
	t.Run("helper not ready", func(t *testing.T) {
		h, fake, connection := diffSSHHost(t, map[string]string{"stash@{1}": diffStashObject})
		connection.setHelper(h.owner, func(helper *sshHelperSnapshot) { helper.State = "starting" })
		if _, code := openDiff(h, "c1", diffArguments(t, "t2", "ssh1", sshStash)); code != "helper_unavailable" || len(fake.calls()) != 0 {
			t.Fatal(code)
		}
	})
	t.Run("pane bound to another generation", func(t *testing.T) {
		h, fake, connection := diffSSHHost(t, map[string]string{"stash@{1}": diffStashObject})
		h.owner.mu.Lock()
		connection.snapshot.Resource.Generation = "A0000000-0000-4000-8000-0000000000FF"
		h.owner.mu.Unlock()
		if _, code := openDiff(h, "c1", diffArguments(t, "t2", "ssh1", sshStash)); code != "stale_context" || len(fake.calls()) != 0 {
			t.Fatal(code)
		}
	})
}

// TestSessionDiffOpenExportFixtures writes the created Diff rows for the Swift
// decoder test in IbudoTests/SessionPaneCreateFixtureTests.swift. Run with
// IBUDO_PANE_FIXTURE_DIR=$PWD/testdata/panes.
func TestSessionDiffOpenExportFixtures(t *testing.T) {
	t.Parallel()
	dir := os.Getenv("IBUDO_PANE_FIXTURE_DIR")
	if dir == "" {
		t.Skip("set IBUDO_PANE_FIXTURE_DIR to export the created pane rows")
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	h, _ := diffHost(t, map[string]string{"stash@{0}": diffStashObject})
	for _, tc := range []struct{ name, id, fixture string }{
		{"diff-uncommitted", "7B5C1E2A-0000-4000-8000-000000000004", "uncommitted"},
		{"diff-stash", "7B5C1E2A-0000-4000-8000-000000000005", "stash"},
	} {
		pinSessionIDs(t, h, tc.id)
		if _, code := openDiff(h, tc.name, diffArguments(t, "t1", "p1", diffFixture(t, tc.fixture))); code != "" {
			t.Fatal(tc.name, code)
		}
		row := paneRowByID(t, h, tc.id)
		row.UpdatedAt = "2027-01-15T09:00:00.000Z"
		data, err := json.MarshalIndent(row, "", "  ")
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, tc.name+".json"), append(data, '\n'), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}
