package git

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"testing"
	"time"

	"ibudo-remote/gitrepository"
)

// scriptedExecutor answers git.run by echoing the first argument. "log" blocks
// until release closes; "diff" prints more than the inline budget.
type scriptedExecutor struct{ release chan struct{} }

func (scriptedExecutor) ValidateBinding(string, string) bool { return true }
func (scriptedExecutor) Close()                              {}
func (e scriptedExecutor) Execute(ctx context.Context, request gitrepository.Request, input *os.File, emit func(gitrepository.Event) error) gitrepository.Result {
	_ = emit(gitrepository.Event{Kind: "started"})
	switch request.Arguments[0] {
	case "log":
		select {
		case <-e.release:
		case <-ctx.Done():
		}
	case "diff":
		_ = emit(gitrepository.Event{Kind: "stdout", Data: bytes.Repeat([]byte("x"), gitInlineBytes+1)})
	default:
		_ = emit(gitrepository.Event{Kind: "stdout", Data: []byte(request.Arguments[0])})
	}
	return gitrepository.Result{DidStart: true}
}

func inlineService(wait time.Duration) (*Service, scriptedExecutor) {
	executor := scriptedExecutor{release: make(chan struct{})}
	g := NewRemote(executor)
	g.InlineWait = wait
	return g, executor
}

func inlineRequest(id, command string, inline bool) Request {
	return Request{Owner: "viewer", ID: id, Inline: inline, Request: gitrepository.Request{
		Method: "git.run", Repository: "repo", Root: "/repo", Arguments: []string{command},
		TimeoutMS: 5000, StdoutLimit: 4 * gitInlineBytes, StderrLimit: 1024,
	}}
}

func decodeStart(t *testing.T, value any) (reply struct {
	State  string
	Inline bool
	Stdout []byte
}) {
	t.Helper()
	data, err := json.Marshal(value)
	if err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(data, &reply); err != nil {
		t.Fatal(err)
	}
	return reply
}

func TestInlineStartReturnsFinishedReadAndReleasesJob(t *testing.T) {
	t.Parallel()
	g, _ := inlineService(time.Second)
	value, code := gitCall(g, "git.command.start", inlineRequest("a", "rev-parse", true))
	if code != "" {
		t.Fatal(code)
	}
	reply := decodeStart(t, value)
	if reply.State != "completed" || !reply.Inline || string(reply.Stdout) != "rev-parse" {
		t.Fatalf("%+v", reply)
	}
	raw, err := json.Marshal(value)
	if err != nil {
		t.Fatal(err)
	}
	var fields map[string]any
	if err := json.Unmarshal(raw, &fields); err != nil {
		t.Fatal(err)
	}
	for _, stream := range []string{"stdout", "stderr", "data"} {
		if _, ok := fields[stream].(string); !ok {
			t.Fatalf("inline %s must marshal as string, not %T (%s)", stream, fields[stream], string(raw))
		}
	}
	// The job was acknowledged, so its pages are gone.
	_, code = gitCall(g, "git.command.page", Request{Owner: "viewer", ID: "a", Repository: "repo", Root: "/repo", Stream: "stdout"})
	if code != "unknown_operation" {
		t.Fatalf("page after inline: %q", code)
	}
}

func TestStartWithoutInlineKeepsStatusPageAckProtocol(t *testing.T) {
	t.Parallel()
	g, _ := inlineService(time.Second)
	value, code := gitCall(g, "git.command.start", inlineRequest("a", "rev-parse", false))
	if code != "" {
		t.Fatal(code)
	}
	if reply := decodeStart(t, value); reply.Inline || reply.Stdout != nil {
		t.Fatalf("old clients must not receive inline output: %+v", reply)
	}
}

func TestInlineStartFallsBackWhenSlowOrLarge(t *testing.T) {
	t.Parallel()
	g, executor := inlineService(20 * time.Millisecond)
	value, code := gitCall(g, "git.command.start", inlineRequest("slow", "log", true))
	if code != "" {
		t.Fatal(code)
	}
	if reply := decodeStart(t, value); reply.Inline || reply.State == "completed" {
		t.Fatalf("slow command must fall back: %+v", reply)
	}
	close(executor.release)
	status := gitWait(t, g, inlineRequest("slow", "log", true))
	if status.State != "completed" {
		t.Fatalf("%+v", status)
	}

	value, code = gitCall(g, "git.command.start", inlineRequest("big", "diff", true))
	if code != "" {
		t.Fatal(code)
	}
	reply := decodeStart(t, value)
	if reply.Inline || reply.State != "completed" {
		t.Fatalf("large output must use pages: %+v", reply)
	}
	page, code := gitCall(g, "git.command.page", Request{Owner: "viewer", ID: "big", Repository: "repo", Root: "/repo", Stream: "stdout", Page: 1})
	if code != "" || len(page.(struct {
		Data []byte `json:"data"`
	}).Data) != 1 {
		t.Fatalf("page: %v %q", page, code)
	}
}

func TestInlineStartLeavesLeasedCommandsRecoverable(t *testing.T) {
	t.Parallel()
	g, _ := inlineService(time.Second)
	value, code := gitCall(g, "git.lease.acquire", Request{Owner: "viewer", Repository: "repo", Root: "/repo", OperationID: "op"})
	if code != "" {
		t.Fatal(code)
	}
	var lease struct{ Lease string }
	data, _ := json.Marshal(value)
	_ = json.Unmarshal(data, &lease)
	request := inlineRequest("m", "commit", true)
	request.Lease = lease.Lease
	value, code = gitCall(g, "git.command.start", request)
	if code != "" {
		t.Fatal(code)
	}
	if reply := decodeStart(t, value); reply.Inline {
		t.Fatalf("mutations keep a retrievable receipt: %+v", reply)
	}
	if status := gitWait(t, g, request); status.StdoutBytes != len("commit") {
		t.Fatalf("%+v", status)
	}
}

func TestPipelinedInputChunksMayArriveOutOfOrder(t *testing.T) {
	t.Parallel()
	g, _ := inlineService(time.Second)
	send := func(offset int, data string) string {
		_, code := gitCall(g, "git.command.input", Request{Owner: "viewer", ID: "in", Repository: "repo", Root: "/repo", Offset: offset, Data: []byte(data)})
		return code
	}
	if code := send(0, "ab"); code != "" {
		t.Fatal(code)
	}
	for _, chunk := range []struct {
		offset int
		data   string
	}{{6, "gh"}, {4, "ef"}, {2, "cd"}} {
		if code := send(chunk.offset, chunk.data); code != "" {
			t.Fatalf("offset %d: %q", chunk.offset, code)
		}
	}
	if code := send(4, "zz"); code != "invalid_request" {
		t.Fatalf("duplicate offset: %q", code)
	}
	request := inlineRequest("in", "status", false)
	request.Request.InputBytes = 8
	if _, code := gitCall(g, "git.command.start", request); code != "" {
		t.Fatal(code)
	}
	g.mu.Lock()
	remaining := len(g.inputs)
	g.mu.Unlock()
	if remaining != 0 {
		t.Fatal("input not consumed")
	}
}

func TestPipelinedInputGapBlocksStart(t *testing.T) {
	t.Parallel()
	g, _ := inlineService(time.Second)
	for _, chunk := range []struct {
		offset int
		data   string
	}{{0, "ab"}, {4, "ef"}} {
		if _, code := gitCall(g, "git.command.input", Request{Owner: "viewer", ID: "gap", Repository: "repo", Root: "/repo", Offset: chunk.offset, Data: []byte(chunk.data)}); code != "" {
			t.Fatal(code)
		}
	}
	request := inlineRequest("gap", "status", false)
	request.Request.InputBytes = 6
	if _, code := gitCall(g, "git.command.start", request); code != "incomplete_input" {
		t.Fatalf("missing middle chunk must not start: %q", code)
	}
}
