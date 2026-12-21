package server

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/exchange"
	"ibudo-terminal-server/internal/hostapi"
)

func snippetFixture(t *testing.T) *hostServices {
	t.Helper()
	storage, _ := storageFixture(t)

	return &hostServices{storage: storage, snippets: exchange.New(), changed: make(chan struct{})}
}
func snippetRun(t *testing.T, h *hostServices, method string, request snippetRequest) (snippetReply, uint64, string) {
	t.Helper()
	input, _ := json.Marshal(request)
	var output bytes.Buffer
	revision, code := h.writeSnippetOperation(context.Background(), method, bytes.NewReader(input), &output)
	var reply snippetReply
	if code == "" {
		if err := json.Unmarshal(output.Bytes(), &reply); err != nil {
			t.Fatal(err)
		}
	}
	return reply, revision, code
}
func TestSnippetsIdentityValidationAndExactBody(t *testing.T) {
	t.Parallel()
	h := snippetFixture(t)
	body := " \r\nline one\r\nline two\x00\n "
	request := snippetRequest{ID: "arbitrary / id\x00", Title: "\u0085\u2007same title\u3000\r\n", Body: body}
	reply, revision, code := snippetRun(t, h, "create", request)
	if code != "" || revision != 1 || reply.Snippet.Title != "same title" || reply.Snippet.Body != body || reply.Snippet.ID != request.ID {
		t.Fatalf("%+v %d %s", reply, revision, code)
	}
	if _, _, code = snippetRun(t, h, "create", request); code != "duplicate_id" {
		t.Fatal(code)
	}
	if h.currentRevision() != 1 {
		t.Fatal("duplicate invalidated")
	}
	request.ID = "second"
	if _, revision, code = snippetRun(t, h, "create", request); code != "" || revision != 2 {
		t.Fatal(revision, code)
	}
	for _, draft := range []snippetRequest{{ID: "blank", Title: "\u0085\u2028", Body: "body"}, {ID: "blank", Title: "title", Body: "\u2007\r\n"}, {Title: "title", Body: "body"}} {
		if _, _, code := snippetRun(t, h, "create", draft); code != "invalid_snippet" {
			t.Fatal(code)
		}
	}
	if h.currentRevision() != 2 {
		t.Fatal("validation invalidated")
	}
	for _, method := range []string{"read", "update", "delete"} {
		reply, revision, code := snippetRun(t, h, method, snippetRequest{ID: "missing", Title: "valid", Body: "valid"})
		if code != "" || revision != 2 || reply.Snippet != nil || reply.Deleted {
			t.Fatal(method, reply, revision, code)
		}
	}
	reply, revision, code = snippetRun(t, h, "delete", request)
	if code != "" || revision != 3 || !reply.Deleted {
		t.Fatal(reply, revision, code)
	}
}
func TestSnippetsDatesOrderingAndLastWriterWins(t *testing.T) {
	t.Parallel()
	h := snippetFixture(t)
	err := h.storage.WithDatabase(context.Background(), func(db *sql.DB) error {
		for _, row := range [][3]string{{"c", "Alpha", "2026-11-12T01:00:00Z"}, {"b", "alpha", "2026-11-12T01:00:00.000Z"}, {"a", "Zulu", "2026-11-12T01:00:00.001Z"}} {
			if _, err := db.Exec("INSERT INTO snippets VALUES(?,?,?,'2020-01-01T00:00:00Z',?)", row[0], row[1], "body", row[2]); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	var output bytes.Buffer
	revision, code := h.writeSnippetOperation(context.Background(), "list", strings.NewReader("{}"), &output)
	if code != "" || revision != 0 {
		t.Fatal(revision, code)
	}
	decoder := json.NewDecoder(&output)
	for _, id := range []string{"a", "b", "c"} {
		var s hostSnippet
		if err := decoder.Decode(&s); err != nil || s.ID != id {
			t.Fatal(s, err)
		}
	}
	first, firstRevision, code := snippetRun(t, h, "update", snippetRequest{ID: "a", Title: "first", Body: "one"})
	if code != "" || firstRevision != 1 || first.Snippet.CreatedAt != "2020-01-01T00:00:00Z" {
		t.Fatal(first, firstRevision, code)
	}
	if len(first.Snippet.UpdatedAt) != len("2026-11-12T01:00:00.000Z") {
		t.Fatal(first.Snippet.UpdatedAt)
	}
	second, secondRevision, code := snippetRun(t, h, "update", snippetRequest{ID: "a", Title: "second", Body: "two"})
	if code != "" || secondRevision != 2 || second.Snippet.Body != "two" {
		t.Fatal(second, secondRevision, code)
	}
	read, readRevision, code := snippetRun(t, h, "read", snippetRequest{ID: "a"})
	if code != "" || readRevision != secondRevision || read.Snippet.Body != "two" {
		t.Fatal(read, readRevision, code)
	}
	if firstRevision >= secondRevision {
		t.Fatal("first snapshot hides later change")
	}
}

type snippetFailWriter struct{}

func (snippetFailWriter) Write([]byte) (int, error) { return 0, errors.New("disk full") }
func TestSnippetsRollbackBeforeInvalidation(t *testing.T) {
	t.Parallel()
	h := snippetFixture(t)
	revision, code := h.writeSnippetOperation(context.Background(), "create", strings.NewReader(`{"id":"rollback","title":"title","body":"body"}`), snippetFailWriter{})
	if code == "" || revision != 0 {
		t.Fatal(revision, code)
	}
	reply, revision, code := snippetRun(t, h, "read", snippetRequest{ID: "rollback"})
	if code != "" || revision != 0 || reply.Snippet != nil {
		t.Fatal(reply, revision, code)
	}
	// A trigger rejects the write before the result is spooled or revision advances.
	if err := h.storage.WithDatabase(context.Background(), func(db *sql.DB) error {
		_, err := db.Exec("CREATE TRIGGER reject_insert BEFORE INSERT ON snippets BEGIN SELECT RAISE(ABORT,'fixture'); END")
		return err
	}); err != nil {
		t.Fatal(err)
	}
	if _, revision, code = snippetRun(t, h, "create", snippetRequest{ID: "reject", Title: "title", Body: "body"}); code == "" || revision != 0 {
		t.Fatal(revision, code)
	}
}
func snippetExchangeCall(t *testing.T, h *hostServices, method string, request exchange.Request) any {
	t.Helper()
	payload, _ := json.Marshal(request)
	value, code, _ := h.executeSnippetExchange("snippets.exchange."+method, payload)
	if code != "" {
		t.Fatal(method, code)
	}
	return value
}
func TestSnippetsLargeExchangeAndNoReplay(t *testing.T) {
	t.Parallel()
	h := snippetFixture(t)
	// Above both normal envelopes and the SSH exchange's 16MiB request cap.
	body := "long body\r\n\x00" + strings.Repeat("a", 17*1024*1024) + "\r\n\x00"
	input, _ := json.Marshal(snippetRequest{ID: "large", Title: "Large", Body: body})
	digest := sha256.Sum256(input)
	receipt := snippetExchangeCall(t, h, "begin", exchange.Request{Method: "create", Size: int64(len(input)), Digest: hex.EncodeToString(digest[:])}).(exchange.Receipt)
	id := receipt.ID
	t.Cleanup(h.snippets.Clear)
	for offset := 0; offset < len(input); offset += exchange.ChunkSize {
		snippetExchangeCall(t, h, "append", exchange.Request{ID: id, Offset: int64(offset), Data: input[offset:min(offset+exchange.ChunkSize, len(input))]})
	}
	snippetExchangeCall(t, h, "submit", exchange.Request{ID: id})
	deadline := time.Now().Add(20 * time.Second)
	for {
		receipt = snippetExchangeCall(t, h, "status", exchange.Request{ID: id}).(exchange.Receipt)
		if receipt.State == "completed" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("timeout")
		}
		time.Sleep(time.Millisecond)
	}
	if receipt.Error != "" || receipt.Revision != 1 {
		t.Fatal(receipt)
	}
	var output bytes.Buffer
	output.Grow(int(receipt.Size))
	for offset := int64(0); offset < receipt.Size; {
		value := snippetExchangeCall(t, h, "page", exchange.Request{ID: id, Offset: offset})
		page := value.(struct {
			ID     string `json:"id"`
			Offset int64  `json:"offset"`
			Data   []byte `json:"data"`
			Size   int64  `json:"size"`
		})
		if offset == 0 || offset+int64(len(page.Data)) >= receipt.Size {
			encoded, _ := json.Marshal(value)
			if len(encoded) > 64*1024 {
				t.Fatal("page exceeds bounded envelope")
			}
		}
		if len(page.Data) == 0 || len(page.Data) > exchange.ChunkSize {
			t.Fatal("bad chunk")
		}
		output.Write(page.Data)
		offset += int64(len(page.Data))
	}
	var reply snippetReply
	if err := json.Unmarshal(output.Bytes(), &reply); err != nil || reply.Snippet.Body != body {
		t.Fatal("body changed", err)
	}
	again := snippetExchangeCall(t, h, "submit", exchange.Request{ID: id}).(exchange.Receipt)
	if again.Revision != 1 || h.currentRevision() != 1 {
		t.Fatal("replayed mutation")
	}
	snippetExchangeCall(t, h, "release", exchange.Request{ID: id})
	payload, _ := json.Marshal(exchange.Request{ID: id})
	if _, code, _ := h.executeSnippetExchange("snippets.exchange.submit", payload); code != "missing_operation" {
		t.Fatal(code)
	}
	// Lists stream the same large record without the response envelope cap.
	var listed bytes.Buffer
	if revision, code := h.writeSnippetOperation(context.Background(), "list", strings.NewReader("{}"), &listed); code != "" || revision != 1 {
		t.Fatal(revision, code)
	}
	var record hostSnippet
	if err := json.NewDecoder(&listed).Decode(&record); err != nil || record.Body != body {
		t.Fatal(err)
	}
	if _, err := io.Copy(io.Discard, &listed); err != nil {
		t.Fatal(err)
	}
}

type snippetBlockingWriter struct {
	entered chan struct{}
	release chan struct{}
	bytes.Buffer
}

func (w *snippetBlockingWriter) Write(data []byte) (int, error) {
	select {
	case <-w.entered:
	default:
		close(w.entered)
		<-w.release
	}
	return w.Buffer.Write(data)
}
func TestSnippetsConcurrentSnapshotDoesNotHideLaterCommit(t *testing.T) {
	t.Parallel()
	h := snippetFixture(t)
	if _, _, code := snippetRun(t, h, "create", snippetRequest{ID: "id", Title: "before", Body: "before"}); code != "" {
		t.Fatal(code)
	}
	writer := &snippetBlockingWriter{entered: make(chan struct{}), release: make(chan struct{})}
	type result struct {
		revision uint64
		code     string
	}
	snapshot := make(chan result, 1)
	go func() {
		revision, code := h.writeSnippetOperation(context.Background(), "list", strings.NewReader("{}"), writer)
		snapshot <- result{revision, code}
	}()
	<-writer.entered
	mutation := make(chan result, 1)
	go func() {
		revision, code := h.writeSnippetOperation(context.Background(), "update", strings.NewReader(`{"id":"id","title":"after","body":"after"}`), io.Discard)
		mutation <- result{revision, code}
	}()
	close(writer.release)
	before, after := <-snapshot, <-mutation
	if before.code != "" || after.code != "" || before.revision != 1 || after.revision != 2 {
		t.Fatal(before, after)
	}
	var record hostSnippet
	if err := json.NewDecoder(&writer.Buffer).Decode(&record); err != nil || record.Body != "before" {
		t.Fatal(record, err)
	}
	if h.currentRevision() <= before.revision {
		t.Fatal("snapshot cursor hides subsequent mutation")
	}
}

func TestSnippetsDirectRoute(t *testing.T) {
	t.Parallel()
	h := freshHost(t)
	h.activity.Committed = nil // exact revision counts below cover snippet invalidations only
	call := func(method, payload string) hostapi.Response {
		return h.execute(context.Background(), hostapi.Request{Version: 1, ID: "probe", Identity: &h.identity, Method: "snippets." + method, Payload: json.RawMessage(payload)})
	}
	must := func(method, payload string) hostapi.Response {
		t.Helper()
		reply := call(method, payload)
		if reply.Error != nil {
			t.Fatal(method, reply.Error)
		}
		return reply
	}
	start := h.currentRevision()
	created := must("create", `{"id":"a","title":"First","body":"echo one"}`)
	var reply snippetReply
	if json.Unmarshal(created.Result, &reply) != nil || reply.Snippet == nil || reply.Snippet.Title != "First" || created.Revision != start+1 || h.currentRevision() != start+1 {
		t.Fatalf("%s %d", created.Result, created.Revision)
	}
	if updated := must("update", `{"id":"a","title":"Renamed","body":"echo two"}`); updated.Revision != start+2 {
		t.Fatal(updated.Revision)
	}
	must("create", `{"id":"b","title":"Second","body":"echo three"}`)
	var list struct{ Snippets []hostSnippet }
	if json.Unmarshal(must("list", `{}`).Result, &list) != nil || len(list.Snippets) != 2 {
		t.Fatalf("%+v", list)
	}
	if json.Unmarshal(must("read", `{"id":"a"}`).Result, &reply) != nil || reply.Snippet.Body != "echo two" {
		t.Fatalf("%+v", reply)
	}
	deleted := must("delete", `{"id":"a"}`)
	if json.Unmarshal(deleted.Result, &reply) != nil || !reply.Deleted || deleted.Revision != start+4 {
		t.Fatalf("%s %d", deleted.Result, deleted.Revision)
	}
	if read := must("read", `{"id":"a"}`); string(read.Result) != `{"snippet":null,"deleted":false}` || read.Revision != start+4 {
		t.Fatalf("%s %d", read.Result, read.Revision)
	}
	if failure := call("create", `{"id":"b","title":"t","body":"b"}`).Error; failure == nil || failure.Code != "duplicate_id" {
		t.Fatal(failure)
	}
	if failure := call("create", `{"id":"c","title":"t","body":"b","tags":["x"]}`).Error; failure == nil || failure.Code != "invalid_request" || !strings.Contains(failure.Message, `field "tags" is not allowed`) {
		t.Fatal(failure)
	}
	if failure := call("read", `{"id":7}`).Error; failure == nil || !strings.Contains(failure.Message, `field "id" has the wrong type`) {
		t.Fatal(failure)
	}
	if h.currentRevision() != start+4 {
		t.Fatal("failed request invalidated")
	}
	// Under the request cap, but JSON escaping makes the reply larger than the response cap.
	escaped := `{"id":"big","title":"t","body":"echo ` + strings.Repeat("<", 500_000) + `"}`
	if failure := call("create", escaped).Error; failure == nil || failure.Code != "too_large" {
		t.Fatal(failure)
	}
	if read := must("read", `{"id":"big"}`); string(read.Result) != `{"snippet":null,"deleted":false}` || h.currentRevision() != start+4 {
		t.Fatalf("oversized reply committed: %s %d", read.Result, h.currentRevision())
	}
	var empty struct{ Snippets []hostSnippet }
	must("delete", `{"id":"b"}`)
	if result := must("list", `{}`).Result; json.Unmarshal(result, &empty) != nil || empty.Snippets == nil || len(empty.Snippets) != 0 {
		t.Fatalf("%s", result)
	}
}
