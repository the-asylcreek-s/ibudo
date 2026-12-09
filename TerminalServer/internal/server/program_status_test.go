package server

import (
	"context"
	"encoding/json"
	"fmt"
	"slices"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/vt"
)

func statusReport(state, id string) vt.StatusEvent {
	return vt.StatusEvent{Type: vt.StatusReport, State: state, ID: id, Progress: -1}
}

func statusIDs(p *programStatusSet) []string {
	var ids []string
	for _, r := range p.published() {
		ids = append(ids, r.ID)
	}
	return ids
}

func TestProgramStatusReportReplacesRecord(t *testing.T) {
	t.Parallel()
	var p programStatusSet
	first := statusReport("blocked", "")
	first.Kind, first.Progress, first.App, first.Title, first.Message = "permission", 40, "terraform", "Plan", "Apply?"
	if !p.apply(first, 1000) {
		t.Fatal("first report did not change the set")
	}
	if !p.apply(statusReport("working", ""), 1000) {
		t.Fatal("replacement did not change the set")
	}
	got := p.published()
	want := programStatusRecord{State: "working", UpdatedAt: 1001}
	if len(got) != 1 || got[0] != want {
		t.Fatalf("a report must replace its record completely: %+v, want %+v", got, want)
	}
}

func TestProgramStatusIdenticalReportKeepsUpdatedAt(t *testing.T) {
	t.Parallel()
	var p programStatusSet
	report := statusReport("working", "a")
	report.Progress = 10
	p.apply(report, 1000)
	if p.apply(report, 5000) {
		t.Fatal("an identical report changed the set")
	}
	if got := p.published()[0].UpdatedAt; got != 1000 {
		t.Fatalf("updatedAt = %d, want 1000", got)
	}
	report.Progress = 11
	p.apply(report, 5000)
	if got := p.published()[0].UpdatedAt; got != 5000 {
		t.Fatalf("updatedAt after a change = %d, want 5000", got)
	}
}

func TestProgramStatusUpdatedAtIncreases(t *testing.T) {
	t.Parallel()
	var p programStatusSet
	p.apply(statusReport("done", "a"), 1000)
	p.apply(statusReport("done", "b"), 1000)
	p.apply(statusReport("done", "c"), 500) // the clock went back
	var times []int64
	for _, r := range p.published() {
		times = append(times, r.UpdatedAt)
	}
	if !slices.Equal(times, []int64{1000, 1001, 1002}) {
		t.Fatalf("updatedAt = %v", times)
	}
}

func TestProgramStatusClear(t *testing.T) {
	t.Parallel()
	var p programStatusSet
	for _, id := range []string{"", "a", "a/b", "a/b/c", "ab", "b"} {
		p.apply(statusReport("working", id), 1)
	}
	if !p.apply(vt.StatusEvent{Type: vt.StatusClear, ID: "a"}, 2) {
		t.Fatal("clear changed nothing")
	}
	if got := statusIDs(&p); !slices.Equal(got, []string{"", "ab", "b"}) {
		t.Fatalf("clearing a removes a and a/..., not ab: %v", got)
	}
	if p.apply(vt.StatusEvent{Type: vt.StatusClear, ID: "missing"}, 3) {
		t.Fatal("clearing an unknown id reported a change")
	}
	p.apply(vt.StatusEvent{Type: vt.StatusClear}, 4)
	if got := statusIDs(&p); len(got) != 0 {
		t.Fatalf("clear with an empty id kept %v", got)
	}
}

func TestProgramStatusCapEvictsLeastRecentlyReported(t *testing.T) {
	t.Parallel()
	var p programStatusSet
	for i := 0; i < maxProgramStatusRecords; i++ {
		p.apply(statusReport("working", fmt.Sprintf("r%02d", i)), 1)
	}
	// r00 is the oldest report, but reporting it again protects it.
	changed := statusReport("working", "r00")
	changed.Progress = 5
	p.apply(changed, 2)
	p.apply(statusReport("working", "new"), 3)
	ids := statusIDs(&p)
	if len(ids) != maxProgramStatusRecords || !slices.Contains(ids, "r00") || !slices.Contains(ids, "new") || slices.Contains(ids, "r01") {
		t.Fatalf("eviction kept %v", ids)
	}
}

func TestProgramStatusPromptStartAndExitKeepOnlyUnseenResults(t *testing.T) {
	t.Parallel()
	var p programStatusSet
	for _, state := range []string{"idle", "working", "blocked", "done", "error"} {
		p.apply(statusReport(state, state), 1)
	}
	if !p.apply(vt.StatusEvent{Type: vt.StatusPromptStart}, 2) {
		t.Fatal("prompt start dropped nothing")
	}
	if got := statusIDs(&p); !slices.Equal(got, []string{"done", "error"}) {
		t.Fatalf("after prompt start: %v", got)
	}
	if p.apply(vt.StatusEvent{Type: vt.StatusPromptStart}, 3) {
		t.Fatal("a second prompt start reported a change")
	}
}

func TestProgramStatusAppResolvesFromNearestAncestor(t *testing.T) {
	t.Parallel()
	var p programStatusSet
	root := statusReport("working", "")
	root.App = "deploy"
	build := statusReport("working", "build")
	build.App = "cargo"
	p.apply(root, 1)
	p.apply(build, 1)
	p.apply(statusReport("working", "build/test"), 1)
	p.apply(statusReport("working", "us-east"), 1)
	apps := map[string]string{}
	for _, r := range p.published() {
		apps[r.ID] = r.App
	}
	if apps["build/test"] != "cargo" || apps["us-east"] != "deploy" || apps["build"] != "cargo" || apps[""] != "deploy" {
		t.Fatalf("apps: %v", apps)
	}
	// The stored app stays raw, so a later change of the parent still shows through.
	p.apply(vt.StatusEvent{Type: vt.StatusClear, ID: "build"}, 2)
	if p.resolvedApp("build/test") != "deploy" {
		t.Fatal("app was resolved at store time")
	}
}

func TestProgramStatusStripsFormattingCharacters(t *testing.T) {
	t.Parallel()
	var p programStatusSet
	report := statusReport("done", "")
	report.App, report.Title, report.Message = "ap\u202ep", "ti\u200btle", "mess\u2066age"
	p.apply(report, 1)
	got := p.published()[0]
	if got.App != "app" || got.Title != "title" || got.Message != "message" {
		t.Fatalf("formatting characters survived: %+v", got)
	}
}

func TestProgramStatusAcknowledgeStopsAtThroughUpdatedAt(t *testing.T) {
	t.Parallel()
	var p programStatusSet
	p.apply(statusReport("done", "a"), 1000)
	p.apply(statusReport("error", "b"), 2000)
	p.apply(statusReport("working", "c"), 1000)
	if p.acknowledge(999) {
		t.Fatal("acknowledged before the record's time")
	}
	if !p.acknowledge(1500) {
		t.Fatal("nothing acknowledged")
	}
	if got := statusIDs(&p); !slices.Equal(got, []string{"b", "c"}) {
		t.Fatalf("after acknowledging through 1500: %v", got)
	}
	p.acknowledge(9999)
	if got := statusIDs(&p); !slices.Equal(got, []string{"c"}) {
		t.Fatalf("a working record is not acknowledgeable: %v", got)
	}
}

func TestProgramStatusSSHCarryKeepsOnlyResults(t *testing.T) {
	t.Parallel()
	s := &server{}
	var p programStatusSet
	p.apply(statusReport("working", "w"), 1000)
	p.apply(statusReport("done", "d"), 1000)
	s.programStatus = map[string]*programStatusSet{"old": &p}
	s.carryProgramStatusLocked("old", "new")
	if got := statusIDs(s.programStatus["new"]); !slices.Equal(got, []string{"d"}) {
		t.Fatalf("carried %v", got)
	}
	// The new set is independent of the old one and keeps the clock moving forward.
	s.programStatus["new"].apply(statusReport("done", "e"), 1)
	if got := statusIDs(&p); !slices.Equal(got, []string{"d", "w"}) {
		t.Fatalf("old set changed: %v", got)
	}
	if e := s.programStatus["new"].published()[1]; e.UpdatedAt <= 1001 {
		t.Fatalf("updatedAt went backwards after carrying: %d", e.UpdatedAt)
	}
	s.carryProgramStatusLocked("absent", "other")
	if s.programStatus["other"] != nil {
		t.Fatal("carried a set that did not exist")
	}
}

// A terminal that reports status shows up in the session read and the stream, and its exit
// drops what is still running.
func TestProgramStatusEndToEnd(t *testing.T) {
	t.Parallel()
	s := streamServer(t)
	seedSession(t, s.host, batchTestSnapshot())
	c := dialStream(t, s)
	c.subscribe("e-1", nil)
	c.expect("session.snapshot")

	_, err := s.get(request{Backend: "ghostty", TerminalID: "p1", Command: &launchCommand{
		Kind: "direct",
		Arguments: []string{"/bin/sh", "-c", `printf '\033]7501;state=working:id=a:progress=30\033\\'; ` +
			`printf '\033]7501;state=done:id=b:app=make:msg=QnVpbHQ=\033\\'; read line`},
	}}, 80, 24)
	if err != nil {
		t.Fatal(err)
	}
	waitStatus := func(match func([]programStatusRecord) bool) []programStatusRecord {
		t.Helper()
		for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(5 * time.Millisecond) {
			if got := sessionRead(t, s.host).ProgramStatus["p1"]; match(got) {
				return got
			}
		}
		t.Fatalf("program status never matched: %+v", sessionRead(t, s.host).ProgramStatus)
		return nil
	}
	got := waitStatus(func(r []programStatusRecord) bool { return len(r) == 2 })
	if got[0].ID != "a" || got[0].State != "working" || got[0].Progress == nil || *got[0].Progress != 30 ||
		got[1].ID != "b" || got[1].State != "done" || got[1].App != "make" || got[1].Message != "Built" {
		t.Fatalf("session read records: %+v", got)
	}
	if read := sessionRead(t, s.host); read.ProgramStatus["p2"] != nil {
		t.Fatalf("another pane got records: %+v", read.ProgramStatus)
	}

	// The stream follows the change without a session write.
	frame := c.expect("session.metadata")
	var metadata struct {
		ProgramStatus map[string][]programStatusRecord `json:"programStatus"`
	}
	if err := json.Unmarshal([]byte(frame.raw), &metadata); err != nil || len(metadata.ProgramStatus["p1"]) == 0 {
		t.Fatalf("session.metadata without records: %s (%v)", frame.raw, err)
	}

	// Exit ends the program: working goes, done stays.
	s.mu.Lock()
	term := s.terminals["p1"]
	s.mu.Unlock()
	term.mu.Lock()
	term.terminate()
	term.mu.Unlock()
	got = waitStatus(func(r []programStatusRecord) bool { return len(r) == 1 })
	if got[0].ID != "b" {
		t.Fatalf("after exit: %+v", got)
	}
}

func TestProgramStatusStreamSnapshotAndMetadataFrames(t *testing.T) {
	t.Parallel()
	s := streamServer(t)
	seedSession(t, s.host, batchTestSnapshot())
	setStatus := func(set *programStatusSet) {
		s.mu.Lock()
		s.programStatus = map[string]*programStatusSet{"p1": set}
		s.mu.Unlock()
		s.host.invalidate(hostapi.DomainSession)
	}
	var working programStatusSet
	working.apply(statusReport("working", ""), 1000)
	setStatus(&working)

	c := dialStream(t, s)
	c.subscribe("f-1", nil)
	snapshot := c.expect("session.snapshot")
	if !strings.Contains(snapshot.raw, `"programStatus":{"p1":[{"id":"","state":"working","updatedAt":1000}]}`) {
		t.Fatal(snapshot.raw)
	}

	var done programStatusSet
	done.apply(statusReport("done", ""), 2000)
	setStatus(&done)
	if frame := c.expect("session.metadata"); !strings.Contains(frame.raw, `"state":"done"`) {
		t.Fatal(frame.raw)
	}

	// The same records again send nothing.
	var same programStatusSet
	same.apply(statusReport("done", ""), 2000)
	setStatus(&same)
	c.expectOnlyReply("probe")

	// Removing every record is still a frame, with an empty object.
	setStatus(&programStatusSet{})
	if frame := c.expect("session.metadata"); !strings.Contains(frame.raw, `"programStatus":{}`) {
		t.Fatal(frame.raw)
	}
}

func TestProgramStatusAcknowledgementFromViewer(t *testing.T) {
	t.Parallel()
	s := streamServer(t)
	var p programStatusSet
	p.apply(statusReport("done", "a"), 1000)
	p.apply(statusReport("done", "b"), 3000)
	s.programStatus = map[string]*programStatusSet{"pane": &p}
	h := s.host
	ack := func(payload string) hostapi.Response {
		return h.execute(context.Background(), hostapi.Request{Version: hostapi.Version, ID: "ack", Identity: &h.identity,
			Method: "terminal.acknowledge_program_status", Payload: []byte(payload)})
	}

	after, changed, _ := h.changeWaitState(0, []hostapi.Domain{hostapi.DomainSession})
	if reply := ack(`{"panes":[{"paneID":"pane","throughUpdatedAt":2000},{"paneID":"unknown","throughUpdatedAt":9}]}`); reply.Error != nil {
		t.Fatalf("acknowledgement: %+v", reply.Error)
	}
	select {
	case <-changed:
	default:
		t.Fatal("acknowledgement did not wake session observers")
	}
	if _, _, relevant := h.changeWaitState(after, []hostapi.Domain{hostapi.DomainSession}); !relevant {
		t.Fatal("acknowledgement did not invalidate the session")
	}
	if got := statusIDs(&p); !slices.Equal(got, []string{"b"}) {
		t.Fatalf("after acknowledgement: %v", got)
	}

	after, _, _ = h.changeWaitState(0, []hostapi.Domain{hostapi.DomainSession})
	if reply := ack(`{"panes":[{"paneID":"pane","throughUpdatedAt":2000}]}`); reply.Error != nil {
		t.Fatalf("repeated acknowledgement: %+v", reply.Error)
	}
	if _, _, relevant := h.changeWaitState(after, []hostapi.Domain{hostapi.DomainSession}); relevant {
		t.Fatal("a no-op acknowledgement invalidated the session")
	}
	if reply := ack(`{"panes":[{"paneID":"pane"}],"extra":1}`); reply.Error == nil || reply.Error.Code != "invalid_request" {
		t.Fatalf("unknown field: %+v", reply)
	}
	s.host.owner = nil
	if reply := ack(`{"panes":[]}`); reply.Error == nil || reply.Error.Code != "unavailable" {
		t.Fatalf("without an owner: %+v", reply)
	}
}
