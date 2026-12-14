package exchange

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"testing"
	"time"
)

var testMethods = []string{"echo"}

func echo(_ context.Context, _ string, input io.Reader, output io.Writer, _ string) (uint64, string) {
	_, _ = io.Copy(output, input)
	return 7, ""
}

func digest(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

func call(t *testing.T, x *Exchanges, operation string, request Request, run runner) (any, string) {
	t.Helper()
	payload, err := json.Marshal(request)
	if err != nil {
		t.Fatal(err)
	}
	result, code, _ := x.Execute(operation, payload, false, testMethods, run)
	return result, code
}

func inlineBegin(data []byte) Request {
	return Request{Method: "echo", Size: int64(len(data)), Digest: digest(data), Data: data}
}

func TestInlineBeginReturnsResultAndReleases(t *testing.T) {
	x := New()
	data := []byte(`{"ok":true}`)
	result, code := call(t, x, "begin", inlineBegin(data), echo)
	receipt, _ := result.(Receipt)
	if code != "" || receipt.State != "completed" || !bytes.Equal(receipt.Result, data) || receipt.Revision != 7 {
		t.Fatalf("unexpected inline reply %+v code=%q", result, code)
	}
	if x.Len() != 0 {
		t.Fatalf("inline result must release the exchange, %d left", x.Len())
	}
}

func TestInlineBeginFallsBackToStatusAndPagesWhenSlow(t *testing.T) {
	x := New()
	x.inlineWait = 5 * time.Millisecond
	release := make(chan struct{})
	slow := func(ctx context.Context, method string, input io.Reader, output io.Writer, id string) (uint64, string) {
		<-release
		return echo(ctx, method, input, output, id)
	}
	data := []byte(`{"slow":1}`)
	result, _ := call(t, x, "begin", inlineBegin(data), slow)
	receipt := result.(Receipt)
	if receipt.State != "running" || receipt.Result != nil || receipt.PageLimit != PageSize {
		t.Fatalf("expected a running receipt, got %+v", receipt)
	}
	close(release)
	deadline := time.Now().Add(2 * time.Second)
	for receipt.State != "completed" {
		if time.Now().After(deadline) {
			t.Fatal("exchange never completed")
		}
		result, _ = call(t, x, "status", Request{ID: receipt.ID}, slow)
		receipt = result.(Receipt)
	}
	if x.Len() != 1 {
		t.Fatalf("the staged path keeps the exchange until release, got %d", x.Len())
	}
	if _, code := call(t, x, "release", Request{ID: receipt.ID}, slow); code != "" || x.Len() != 0 {
		t.Fatalf("release failed: %q, %d left", code, x.Len())
	}
}

func TestInlineBeginRejectsBadPayloads(t *testing.T) {
	x := New()
	data := []byte(`{"ok":true}`)
	for name, request := range map[string]Request{
		"digest mismatch": {Method: "echo", Size: int64(len(data)), Digest: digest([]byte("other")), Data: data},
		"size mismatch":   {Method: "echo", Size: int64(len(data)) + 1, Digest: digest(data), Data: data},
		"too large":       inlineBegin(bytes.Repeat([]byte("x"), ChunkSize+1)),
		"offset":          {Method: "echo", Size: int64(len(data)), Digest: digest(data), Data: data, Offset: 1},
	} {
		if _, code := call(t, x, "begin", request, echo); code != "invalid_request" {
			t.Errorf("%s: code %q", name, code)
		}
	}
	if x.Len() != 0 {
		t.Fatalf("rejected begins left %d exchanges", x.Len())
	}
}

func stage(t *testing.T, x *Exchanges, data []byte) Receipt {
	t.Helper()
	result, code := call(t, x, "begin", Request{Method: "echo", Size: int64(len(data)), Digest: digest(data)}, echo)
	receipt, _ := result.(Receipt)
	if code != "" {
		t.Fatalf("begin: %q", code)
	}
	for offset := 0; offset < len(data); offset += ChunkSize {
		end := min(offset+ChunkSize, len(data))
		if _, code := call(t, x, "append", Request{ID: receipt.ID, Offset: int64(offset), Data: data[offset:end]}, echo); code != "" {
			t.Fatalf("append: %q", code)
		}
	}
	call(t, x, "submit", Request{ID: receipt.ID}, echo)
	for range 200 {
		result, _ = call(t, x, "status", Request{ID: receipt.ID}, echo)
		if receipt = result.(Receipt); receipt.State == "completed" {
			return receipt
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatal("exchange never completed")
	return receipt
}

func TestPagesDefaultToChunkSizeAndHonorPageSize(t *testing.T) {
	x := New()
	data := bytes.Repeat([]byte("a"), 3*ChunkSize+10)
	receipt := stage(t, x, data)
	if receipt.PageLimit != PageSize {
		t.Fatalf("receipts advertise the page limit, got %d", receipt.PageLimit)
	}
	type page struct {
		Data []byte `json:"data"`
	}
	size := func(request Request) int {
		request.ID = receipt.ID
		result, code := call(t, x, "page", request, echo)
		if code != "" {
			t.Fatalf("page: %q", code)
		}
		encoded, _ := json.Marshal(result)
		var decoded page
		if err := json.Unmarshal(encoded, &decoded); err != nil {
			t.Fatal(err)
		}
		return len(decoded.Data)
	}
	if got := size(Request{}); got != ChunkSize {
		t.Fatalf("a client that sends no pageSize keeps %d-byte pages, got %d", ChunkSize, got)
	}
	if got := size(Request{PageSize: PageSize}); got != len(data) {
		t.Fatalf("a large pageSize returns the rest of a small result, got %d", got)
	}
	if got := size(Request{PageSize: 1000, Offset: 0}); got != 1000 {
		t.Fatalf("pageSize narrows the page, got %d", got)
	}
	if got := size(Request{PageSize: 10 * PageSize}); got != len(data) {
		t.Fatalf("pageSize is capped at %d, got %d", PageSize, got)
	}
	if _, code := call(t, x, "status", Request{ID: receipt.ID, PageSize: 1}, echo); code != "invalid_request" {
		t.Fatalf("pageSize is only for page, got %q", code)
	}
}
