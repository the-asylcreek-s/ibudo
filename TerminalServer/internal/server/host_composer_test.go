package server

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"slices"
	"strings"
	"testing"
	"time"
	"unicode/utf8"

	"ibudo-terminal-server/internal/hostapi"
)

// Also used by ServerComposerServiceTests.swift to pin the Go/Swift wire shape.
const composerOwnerFixture = `{"id":"note-1","location":{"kind":"ownerFile","path":"/repo/a.txt","rootPath":"/repo"},"lineRange":{"startLine":2,"endLine":3},"selectedText":"one\ntwo","selectedTextWasTruncated":true,"commentText":"Explain this.","diffSide":"new","diffProvenance":{"sourceKey":"diff","anchor":{"start":{"fileID":"a","lineID":"2","side":"new","offset":0},"end":{"fileID":"a","lineID":"3","side":"new","offset":3}},"selectedTextDigest":"digest","lane":"unstaged","contextLines":3}}`

const composerSSHFixture = `{"id":"ssh-note","location":{"kind":"ssh","path":"/repo/a.txt","rootPath":"/repo","sourcePaneContentID":"pane","launchIdentity":{"kind":"profile","profileID":"9AE01BE0-9527-4A9C-A1B1-EA9895319DE3","profileRevision":1,"snapshot":{"address":"owner.example","authenticationMode":"agent_or_default","identityFileReferences":[],"supportedOptions":{"setEnv":[]}}},"sourceName":"Owner","sourceTarget":{"locality":"remote","paneContentID":"pane","cwdSource":"ssh_remote","path":"/repo","remoteConnectionGeneration":"76EDC291-CBFE-4FBA-AD84-0DAA7B24F726","remoteCapabilitySessionID":"cap","remoteSession":{"remoteCapabilitySessionID":"cap","paneContentID":"pane","connectionGeneration":"generation"},"remoteTool":{"remoteCapabilitySessionID":"cap","paneContentID":"pane","connectionGeneration":"generation","toolKind":"nvim","toolInstanceID":"tool","toolGeneration":9007199254740993},"registrationGeneration":5}},"lineRange":{"startLine":1,"endLine":1},"selectedText":"a","selectedTextWasTruncated":false,"commentText":"Explain this."}`

func composerServer(t *testing.T) *server {
	t.Helper()
	h := sessionFixture(t)
	sessionSQL(t, h, `INSERT INTO session_windows (id,selected_workspace_id,payload,updated_at) VALUES ('window','workspace','{}','now');
		INSERT INTO session_workspaces VALUES ('workspace','window',0,'{}','now');
		INSERT INTO session_workspace_tabs (id,window_id,workspace_id,position,payload,updated_at)
		VALUES ('tab','window','workspace',0,'{}','now'), ('other','window','workspace',1,'{}','now');`)
	return &server{host: h}
}

func composerRPC(t *testing.T, s *server, method string, payload string) hostapi.Response {
	t.Helper()
	return hostExchange(t, s, hostapi.Request{
		Version: 1, ID: "composer-test", Identity: &s.host.identity, Method: method, Payload: json.RawMessage(payload),
	})
}

func requireComposerCode(t *testing.T, reply hostapi.Response, code string) {
	t.Helper()
	if reply.Error == nil || reply.Error.Code != code {
		t.Fatalf("want %s, got %+v %s", code, reply.Error, reply.Result)
	}
}

func requireComposerChange(t *testing.T, reply hostapi.Response, changed bool, revision uint64) {
	t.Helper()
	if reply.Error != nil || reply.Revision != revision || string(reply.Result) != fmt.Sprintf(`{"changed":%t}`, changed) {
		t.Fatalf("want changed=%t at %d, got %+v %s", changed, revision, reply, reply.Result)
	}
}

func TestComposerFramedPeersAndRetries(t *testing.T) {
	t.Parallel()
	s := composerServer(t)
	info := hostExchange(t, s, hostapi.Request{Version: 1, ID: "info", Method: "server.info"})
	var advertised hostapi.Info
	if info.Error != nil || json.Unmarshal(info.Result, &advertised) != nil {
		t.Fatal(info)
	}
	for _, method := range []string{"composer.list", "composer.add", "composer.remove", "composer.update"} {
		if !slices.Contains(advertised.Methods, method) {
			t.Fatal("missing method", method)
		}
	}
	const list = `{"workspaceTabID":"tab"}`
	initial := composerRPC(t, s, "composer.list", list)
	if initial.Error != nil || string(initial.Result) != `{"comments":[]}` {
		t.Fatal(initial)
	}
	stale := s.host.identity
	stale.Epoch = "stale"
	for _, identity := range []*hostapi.Identity{nil, &stale, {ServerID: "different-owner", Epoch: s.host.identity.Epoch}} {
		requireComposerCode(t, hostExchange(t, s, hostapi.Request{
			Version: 1, ID: "stale", Identity: identity, Method: "composer.list", Payload: json.RawMessage(list),
		}), "stale_identity")
	}

	// Keep a first peer's wait open while a second connection appends.
	waiter, peer := net.Pipe()
	defer waiter.Close()
	go s.handle(peer)
	if err := waiter.SetDeadline(time.Now().Add(3 * time.Second)); err != nil {
		t.Fatal(err)
	}
	waitPayload := fmt.Sprintf(`{"after":%d,"domains":["composer"]}`, initial.Revision)
	if err := json.NewEncoder(waiter).Encode(request{Op: "service", Service: &hostapi.Request{
		Version: 1, ID: "wait", Identity: &s.host.identity, Method: "changes.wait", Payload: json.RawMessage(waitPayload),
	}}); err != nil {
		t.Fatal(err)
	}

	add := func(fixture string) hostapi.Response {
		return composerRPC(t, s, "composer.add", `{"workspaceTabID":"tab","comment":`+fixture+`}`)
	}
	requireComposerChange(t, add(composerOwnerFixture), true, initial.Revision+1)
	var waited struct{ Service hostapi.Response }
	if err := json.NewDecoder(waiter).Decode(&waited); err != nil {
		t.Fatal(err)
	}
	requireHostWaitRevision(t, waited.Service, initial.Revision+1)
	requireComposerChange(t, add(composerSSHFixture), true, initial.Revision+2)
	requireComposerChange(t, add(composerOwnerFixture), false, initial.Revision+2)
	reordered := strings.Replace(composerOwnerFixture, `"fileID":"a","lineID":"2"`, `"lineID":"2","fileID":"a"`, 1)
	requireComposerChange(t, add(reordered), false, initial.Revision+2)

	reply := composerRPC(t, s, "composer.list", list)
	if reply.Error != nil || reply.Revision != initial.Revision+2 {
		t.Fatal(reply)
	}
	var got composerListResult
	if err := json.Unmarshal(reply.Result, &got); err != nil || len(got.Comments) != 2 {
		t.Fatalf("list: %s (%v)", reply.Result, err)
	}
	for i, fixture := range []string{composerOwnerFixture, composerSSHFixture} {
		var canonical composerComment
		if err := json.Unmarshal([]byte(fixture), &canonical); err != nil {
			t.Fatal(err)
		}
		expected, err := json.Marshal(canonical)
		if err != nil || !bytes.Equal(got.Comments[i], expected) {
			t.Fatalf("fixture %d changed: %s (%v)", i, got.Comments[i], err)
		}
	}
	if !bytes.Contains(got.Comments[1], []byte("9007199254740993")) {
		t.Fatal("loss of captured generation precision")
	}
	const remove = `{"workspaceTabID":"tab","commentIDs":["note-1","absent","ssh-note","note-1"]}`
	requireComposerCode(t, add(strings.Replace(composerOwnerFixture, "Explain this.", "Change this.", 1)), "id_conflict")
	requireComposerChange(t, composerRPC(t, s, "composer.remove", remove), true, initial.Revision+3)
	requireComposerChange(t, composerRPC(t, s, "composer.remove", remove), false, initial.Revision+3)
	requireComposerChange(t, add(composerOwnerFixture), false, initial.Revision+3)
	requireComposerCode(t, add(strings.Replace(composerOwnerFixture, "Explain this.", "Change this.", 1)), "id_conflict")
	if reply := composerRPC(t, s, "composer.list", list); reply.Revision != initial.Revision+3 || string(reply.Result) != `{"comments":[]}` {
		t.Fatal(reply)
	}
}

func TestComposerRemovedIDRetention(t *testing.T) {
	t.Parallel()
	s := composerServer(t)
	h := s.host
	var base composerComment
	if err := json.Unmarshal([]byte(composerOwnerFixture), &base); err != nil {
		t.Fatal(err)
	}
	appendID := func(id string, wantChanged bool) {
		t.Helper()
		comment := base
		comment.ID = id
		if changed, code := h.appendComposerComment("tab", comment); changed != wantChanged || code != "" {
			t.Fatalf("append %q: changed=%t code=%q, want changed=%t", id, changed, code, wantChanged)
		}
	}
	removeIDs := func(ids ...string) {
		t.Helper()
		revision := h.currentRevision()
		encodedIDs, err := json.Marshal(ids)
		if err != nil {
			t.Fatal(err)
		}
		reply := composerRPC(t, s, "composer.remove", fmt.Sprintf(`{"workspaceTabID":"tab","commentIDs":%s}`, encodedIDs))
		requireComposerChange(t, reply, true, revision+1)
	}

	// Added first, removed last. Eviction follows removal order.
	appendID("recent", true)
	const batchSize = 32
	for baseIdx := 0; baseIdx < 1024; baseIdx += batchSize {
		batch := make([]string, 0, batchSize)
		for offset := range batchSize {
			id := fmt.Sprintf("removed-%d", baseIdx+offset)
			appendID(id, true)
			batch = append(batch, id)
		}
		removeIDs(batch...)
	}
	appendID("removed-0", false)
	removeIDs("recent")
	revision := h.currentRevision()
	appendID("recent", false)
	appendID("removed-1", false)
	if h.currentRevision() != revision {
		t.Fatal("retry changed the composer revision")
	}
	appendID("removed-0", true)
	appendID("new", true)
}

func TestComposerLocationWireFixtures(t *testing.T) {
	t.Parallel()
	data, err := os.ReadFile("../../testdata/composer-location-wire.json")
	if err != nil {
		t.Fatal(err)
	}
	var fixtures []struct {
		Name        string
		DecodedPath *string
		Comment     json.RawMessage
	}
	if err := json.Unmarshal(data, &fixtures); err != nil {
		t.Fatal(err)
	}
	for _, fixture := range fixtures {
		t.Run(fixture.Name, func(t *testing.T) {
			s := composerServer(t)
			add := composerRPC(t, s, "composer.add", `{"workspaceTabID":"tab","comment":`+string(fixture.Comment)+`}`)
			if fixture.DecodedPath != nil {
				requireComposerChange(t, add, true, 1)
				return
			}
			requireComposerCode(t, add, "invalid_request")
			var comment composerComment
			if err := json.Unmarshal(fixture.Comment, &comment); err == nil {
				if changed, code := s.host.appendComposerComment("tab", comment); changed || code != "invalid_request" {
					t.Fatalf("append: changed=%t code=%q", changed, code)
				}
			}
			list := composerRPC(t, s, "composer.list", `{"workspaceTabID":"tab"}`)
			if list.Error != nil || list.Revision != 0 || string(list.Result) != `{"comments":[]}` {
				t.Fatalf("list after rejection: %+v %s", list, list.Result)
			}
		})
	}
}

// The app sends the Diff pane context as diffContext (IBD-361); listing must return it unchanged.
func TestComposerKeepsDiffContext(t *testing.T) {
	t.Parallel()
	s := composerServer(t)
	comment := strings.Replace(composerOwnerFixture, `"contextLines":3`, `"diffContext":{"repoRoot":"/repo"},"contextLines":3`, 1)
	requireComposerChange(t, composerRPC(t, s, "composer.add", `{"workspaceTabID":"tab","comment":`+comment+`}`), true, 1)
	list := composerRPC(t, s, "composer.list", `{"workspaceTabID":"tab"}`)
	if list.Error != nil || !strings.Contains(string(list.Result), `"diffContext":{"repoRoot":"/repo"}`) {
		t.Fatalf("list: %+v %s", list, list.Result)
	}
}

func TestComposerPrunesOnlyCommittedSessionChanges(t *testing.T) {
	t.Parallel()
	s := composerServer(t)
	h := s.host
	initial := sessionRead(t, h)
	var comment composerComment
	if err := json.Unmarshal([]byte(composerOwnerFixture), &comment); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"tab", "other"} {
		if changed, code := h.appendComposerComment(id, comment); !changed || code != "" {
			t.Fatal(id, changed, code)
		}
	}
	data, err := json.Marshal(sessionResetRequest{initial.SessionRevision, sessionResetKeys{[]string{}}})
	if err != nil {
		t.Fatal(err)
	}
	if _, code := h.writeSessionOperation(context.Background(), "reset", bytes.NewReader(data), failingSessionOutput{}, ""); code != "storage_unavailable" {
		t.Fatal(code)
	}
	const listOther = `{"workspaceTabID":"other"}`
	if reply := composerRPC(t, s, "composer.list", listOther); reply.Error != nil || reply.Revision != 2 || !bytes.Contains(reply.Result, []byte(comment.ID)) {
		t.Fatal(reply)
	}
	if _, code := runCommand(h, "close-other", "tab.close", closeTabArguments("other", true)); code != "" || h.currentRevision() != 4 {
		t.Fatal(h.currentRevision(), code)
	}
	requireComposerCode(t, composerRPC(t, s, "composer.list", listOther), "tab_not_found")
	if changed, code := h.appendComposerComment("other", comment); changed || code != "tab_not_found" {
		t.Fatal(changed, code)
	}
	if reply := composerRPC(t, s, "composer.list", `{"workspaceTabID":"tab"}`); reply.Error != nil || !bytes.Contains(reply.Result, []byte(comment.ID)) {
		t.Fatal(reply)
	}

	current := sessionRead(t, h)
	reset, err := json.Marshal(sessionResetRequest{current.SessionRevision, sessionResetKeys{[]string{}}})
	if err != nil {
		t.Fatal(err)
	}
	if _, code := h.writeSessionOperation(context.Background(), "reset", bytes.NewReader(reset), failingSessionOutput{}, ""); code != "storage_unavailable" {
		t.Fatal(code)
	}
	if changed, code := h.appendComposerComment("tab", comment); changed || code != "" || h.currentRevision() != 4 {
		t.Fatal(changed, code, h.currentRevision())
	}
	var out bytes.Buffer
	if revision, code := h.writeSessionOperation(context.Background(), "reset", bytes.NewReader(reset), &out, ""); code != "" || revision != 6 {
		t.Fatal(revision, code)
	}
	if changed, code := h.appendComposerComment("tab", comment); changed || code != "tab_not_found" {
		t.Fatal(changed, code)
	}
	// Reusing a deleted tab ID starts a new lifetime with no comments or tombstones.
	seedSession(t, h, initial.Snapshot)
	if changed, code := h.appendComposerComment("tab", comment); !changed || code != "" {
		t.Fatal(changed, code)
	}
	if changed, code := h.appendComposerComment("other", comment); !changed || code != "" {
		t.Fatal(changed, code)
	}
}

func TestComposerLimitsAndFrameAllowance(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		method string
		limit  int
	}{{"composer.add", 1 << 20}, {"composer.list", 64 << 10}, {"composer.remove", 64 << 10}} {
		t.Run(tc.method, func(t *testing.T) {
			s := composerServer(t)
			payload := fmt.Sprintf(`{"workspaceTabID":"tab","padding":"%s"}`, strings.Repeat("x", tc.limit))
			requireComposerCode(t, composerRPC(t, s, tc.method, payload), "invalid_request")
		})
	}

	s := composerServer(t)
	base := composerComment{
		ID: "large", Location: composerLocation{Kind: "ownerFile", Path: "/a"},
		LineRange: composerLineRange{1, 1}, CommentText: strings.Repeat("c", composerTextLimit),
		SelectedText: strings.Repeat("x", composerSelectionLimit-1) + "é",
	}
	add := func(c composerComment) hostapi.Response {
		t.Helper()
		data, err := json.Marshal(c)
		if err != nil {
			t.Fatal(err)
		}
		return composerRPC(t, s, "composer.add", `{"workspaceTabID":"tab","comment":`+string(data)+`}`)
	}
	malformed := base
	malformed.SelectedText = strings.Repeat("\x80", composerSelectionLimit+1)
	if changed, code := s.host.appendComposerComment("tab", malformed); changed || code != "invalid_request" {
		t.Fatal(changed, code)
	}
	requireComposerChange(t, add(base), true, 1)
	reply := composerRPC(t, s, "composer.list", `{"workspaceTabID":"tab"}`)
	var listed struct{ Comments []composerComment }
	if reply.Error != nil || json.Unmarshal(reply.Result, &listed) != nil || len(listed.Comments) != 1 {
		t.Fatal("failed to list large selection", reply.Error)
	}
	selected := listed.Comments[0]
	if !selected.SelectedTextWasTruncated || len(selected.SelectedText) != composerSelectionLimit-1 || !utf8.ValidString(selected.SelectedText) {
		t.Fatal("invalid selected-text truncation")
	}

	invalid := []func(*composerComment){
		func(c *composerComment) { c.ID = "" },
		func(c *composerComment) { c.ID = strings.Repeat("é", composerIDLimit/2+1) },
		func(c *composerComment) { c.LineRange.StartLine = 0 },
		func(c *composerComment) { c.LineRange.EndLine = c.LineRange.StartLine - 1 },
		func(c *composerComment) { c.CommentText = "\t \n" },
		func(c *composerComment) { c.CommentText += "x" },
		func(c *composerComment) { c.Location.Kind = "unknown" },
	}
	for _, edit := range invalid {
		comment := base
		edit(&comment)
		requireComposerCode(t, add(comment), "invalid_request")
	}
	ids := strings.Repeat(`"id",`, composerItemLimit) + `"last"`
	requireComposerCode(t, composerRPC(t, s, "composer.remove", `{"workspaceTabID":"tab","commentIDs":[`+ids+`]}`), "invalid_request")

	// At least one valid, under-count entry is refused by the independent byte cap.
	for i := 2; i <= 14; i++ {
		base.ID = fmt.Sprint(i)
		requireComposerChange(t, add(base), true, uint64(i))
	}
	base.ID = "15"
	requireComposerCode(t, add(base), "too_large")
	const removeLarge = `{"workspaceTabID":"tab","commentIDs":["large"]}`
	requireComposerChange(t, composerRPC(t, s, "composer.remove", removeLarge), true, 15)
	requireComposerChange(t, add(base), true, 16)
	base.SelectedText = ""
	base.CommentText = "small"
	base.ID = strings.Repeat("x", composerIDLimit)
	requireComposerChange(t, add(base), true, 17)
	for i := 15; i < composerItemLimit; i++ {
		base.ID = fmt.Sprintf("small-%d", i)
		if changed, code := s.host.appendComposerComment("tab", base); !changed || code != "" {
			t.Fatal(i, changed, code)
		}
	}
	base.ID = "over-count"
	requireComposerCode(t, add(base), "too_large")
}

func TestComposerUpdate(t *testing.T) {
	t.Parallel()
	s := composerServer(t)
	const list = `{"workspaceTabID":"tab"}`
	update := func(tab, id, text string) hostapi.Response {
		payload, err := json.Marshal(map[string]string{"workspaceTabID": tab, "commentID": id, "commentText": text})
		if err != nil {
			t.Fatal(err)
		}
		return composerRPC(t, s, "composer.update", string(payload))
	}
	add := func(fixture string) hostapi.Response {
		return composerRPC(t, s, "composer.add", `{"workspaceTabID":"tab","comment":`+fixture+`}`)
	}
	requireComposerChange(t, add(composerOwnerFixture), true, 1)
	requireComposerChange(t, add(composerSSHFixture), true, 2)

	// A peer waiting on the composer domain wakes on the edit.
	waiter, peer := net.Pipe()
	defer waiter.Close()
	go s.handle(peer)
	if err := waiter.SetDeadline(time.Now().Add(3 * time.Second)); err != nil {
		t.Fatal(err)
	}
	if err := json.NewEncoder(waiter).Encode(request{Op: "service", Service: &hostapi.Request{
		Version: 1, ID: "wait", Identity: &s.host.identity, Method: "changes.wait", Payload: json.RawMessage(`{"after":2,"domains":["composer"]}`),
	}}); err != nil {
		t.Fatal(err)
	}
	requireComposerChange(t, update("tab", "note-1", "Edited."), true, 3)
	var waited struct{ Service hostapi.Response }
	if err := json.NewDecoder(waiter).Decode(&waited); err != nil {
		t.Fatal(err)
	}
	requireHostWaitRevision(t, waited.Service, 3)

	// Only the text changes, and the entry keeps its position.
	var edited composerComment
	if err := json.Unmarshal([]byte(composerOwnerFixture), &edited); err != nil {
		t.Fatal(err)
	}
	edited.CommentText = "Edited."
	want, err := json.Marshal(edited)
	if err != nil {
		t.Fatal(err)
	}
	reply := composerRPC(t, s, "composer.list", list)
	var got composerListResult
	if err := json.Unmarshal(reply.Result, &got); err != nil || len(got.Comments) != 2 || !bytes.Equal(got.Comments[0], want) {
		t.Fatalf("list after update: %s (%v)", reply.Result, err)
	}
	if !bytes.Contains(got.Comments[1], []byte(`"id":"ssh-note"`)) {
		t.Fatalf("order changed: %s", reply.Result)
	}

	// Identical text publishes nothing.
	requireComposerChange(t, update("tab", "note-1", "Edited."), false, 3)

	requireComposerCode(t, update("tab", "note-1", " \t\n"), "invalid_request")
	requireComposerCode(t, update("tab", "note-1", strings.Repeat("x", composerTextLimit+1)), "invalid_request")
	requireComposerCode(t, update("tab", "", "x"), "invalid_request")
	requireComposerCode(t, update("tab", "absent", "x"), "not_found")
	requireComposerCode(t, update("other", "note-1", "x"), "not_found")
	requireComposerCode(t, update("missing", "note-1", "x"), "tab_not_found")
	if reply := composerRPC(t, s, "composer.list", list); reply.Revision != 3 {
		t.Fatal("rejected updates published a change", reply)
	}

	// A retried add of the original body is still a no-op. Other content conflicts.
	requireComposerChange(t, add(composerOwnerFixture), false, 3)
	requireComposerCode(t, add(strings.Replace(composerOwnerFixture, "Explain this.", "Other.", 1)), "id_conflict")

	// Removed comments cannot be edited.
	requireComposerChange(t, composerRPC(t, s, "composer.remove", `{"workspaceTabID":"tab","commentIDs":["note-1"]}`), true, 4)
	requireComposerCode(t, update("tab", "note-1", "x"), "not_found")
}

func TestComposerUpdateRespectsTabByteLimit(t *testing.T) {
	t.Parallel()
	s := composerServer(t)
	base := composerComment{
		ID: "large", Location: composerLocation{Kind: "ownerFile", Path: "/a"},
		LineRange: composerLineRange{1, 1}, CommentText: "c",
		SelectedText: strings.Repeat("x", composerSelectionLimit),
	}
	for i := 0; i < 15; i++ {
		base.ID = fmt.Sprint(i)
		if changed, code := s.host.appendComposerComment("tab", base); !changed || code != "" {
			t.Fatal(i, changed, code)
		}
	}
	text := strings.Repeat("c", composerTextLimit)
	for i := 0; ; i++ {
		if i == 15 {
			t.Fatal("the byte limit never applied")
		}
		changed, code := func() (bool, string) {
			s.host.sessionMu.Lock()
			defer s.host.sessionMu.Unlock()
			return s.host.updateComposerCommentLocked("tab", fmt.Sprint(i), text)
		}()
		if code == "too_large" {
			break
		}
		if !changed || code != "" {
			t.Fatal(i, changed, code)
		}
	}
}
