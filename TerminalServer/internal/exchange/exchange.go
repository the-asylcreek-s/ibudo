package exchange

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"slices"
	"strings"
	"sync"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

// ChunkSize bounds one append. A request is capped at hostapi.RequestLimit, which a base64 chunk of
// this size stays under.
const ChunkSize = 32 * 1024

// PageSize is the largest page a client that sends pageSize can ask for. Pages stay well under
// hostapi.PayloadLimit once base64 encoded. Clients that send no pageSize get ChunkSize pages.
const PageSize = 256 * 1024

// InlineResultLimit bounds a result returned in the receipt of an inline begin.
const InlineResultLimit = 64 * 1024

const Lifetime = 10 * time.Minute

// inlineWait is how long an inline begin waits for its result before answering with the running receipt.
const inlineWait = 250 * time.Millisecond

type Exchanges struct {
	mu         sync.Mutex
	entries    map[string]*staged
	inlineWait time.Duration
}
type runner func(context.Context, string, io.Reader, io.Writer, string) (uint64, string)

type staged struct {
	directOwner    bool
	method, digest string
	size           int64
	input, output  *os.File
	receipt        Receipt
	timer          *time.Timer
	done           chan struct{}
}
type Receipt struct {
	ID       string `json:"id"`
	State    string `json:"state"`
	Received int64  `json:"received"`
	Size     int64  `json:"size"`
	Revision uint64 `json:"revision"`
	Error    string `json:"error,omitempty"`
	// PageLimit tells a client that it may send pageSize up to this many bytes. Older servers omit it.
	PageLimit int64 `json:"pageLimit,omitempty"`
	// Result carries a small completed result of an inline begin. The server has already
	// released the exchange when it is set.
	Result []byte `json:"result,omitempty"`
}
type Request struct {
	ID       string `json:"id,omitempty"`
	Method   string `json:"method,omitempty"`
	Size     int64  `json:"size,omitempty"`
	Digest   string `json:"digest,omitempty"`
	Offset   int64  `json:"offset,omitempty"`
	Data     []byte `json:"data,omitempty"`
	PageSize int64  `json:"pageSize,omitempty"`
}

func New() *Exchanges {
	return &Exchanges{entries: make(map[string]*staged), inlineWait: inlineWait}
}
func spool() (*os.File, error) {
	file, err := os.CreateTemp("", "ibudo-exchange-*")
	if err != nil {
		return nil, err
	}
	if err = os.Remove(file.Name()); err != nil {
		file.Close()
		return nil, err
	}
	return file, nil
}
func (x *Exchanges) remove(id string) {
	entry := x.entries[id]
	if entry == nil {
		return
	}
	if entry.input != nil {
		entry.input.Close()
	}
	if entry.output != nil {
		entry.output.Close()
	}
	entry.timer.Stop()
	delete(x.entries, id)
}
func (x *Exchanges) expire(id string) {
	x.mu.Lock()
	defer x.mu.Unlock()
	if entry := x.entries[id]; entry != nil {
		if entry.receipt.State == "running" {
			entry.timer.Reset(Lifetime)
		} else {
			x.remove(id)
		}
	}
}

// detail explains an invalid_request by field or inner method name only. It is
// returned to the caller and never stored in a receipt.
//
// A begin that carries the whole payload in data runs the operation at once and, when it finishes
// quickly with a small result, answers with that result and releases the exchange. It is meant for
// reads: the caller never learns the ID of an exchange whose reply is lost.
func (x *Exchanges) Execute(operation string, payload json.RawMessage, directOwner bool, methods []string, run runner) (result any, code, detail string) {
	var inline *staged
	result, code, detail = x.execute(operation, payload, directOwner, methods, run, &inline)
	if inline == nil {
		return result, code, detail
	}
	return x.inlineReply(inline), "", ""
}

// inlineReply waits briefly for an inline begin to finish. The running receipt answers otherwise,
// and the caller continues with status and page.
func (x *Exchanges) inlineReply(entry *staged) Receipt {
	timer := time.NewTimer(x.inlineWait)
	defer timer.Stop()
	select {
	case <-entry.done:
	case <-timer.C:
	}
	x.mu.Lock()
	defer x.mu.Unlock()
	receipt := entry.receipt
	if receipt.State != "completed" || receipt.Error != "" || receipt.Size == 0 || receipt.Size > InlineResultLimit || x.entries[receipt.ID] != entry {
		return receipt
	}
	data := make([]byte, receipt.Size)
	if _, err := entry.output.ReadAt(data, 0); err != nil && err != io.EOF {
		return receipt
	}
	x.remove(receipt.ID)
	receipt.Result = data
	return receipt
}

// execute handles one request under the lock. An inline begin sets *inline to its running entry.
func (x *Exchanges) execute(operation string, payload json.RawMessage, directOwner bool, methods []string, run runner, inline **staged) (result any, code, detail string) {
	invalid := func(err error) (any, string, string) { return nil, "invalid_request", hostapi.RequestErrorDetail(err) }
	var request Request
	if err := hostapi.Decode(payload, &request); err != nil {
		return invalid(err)
	}
	x.mu.Lock()
	defer x.mu.Unlock()
	if operation != "page" && request.PageSize != 0 {
		return invalid(hostapi.FieldProblem("pageSize", "is only allowed on page"))
	}
	if operation == "begin" {
		if request.ID != "" {
			return invalid(hostapi.FieldProblem("id", "is not allowed on begin"))
		}
		if request.Offset != 0 {
			return invalid(hostapi.FieldProblem("offset", "is not allowed on begin"))
		}
		if request.Size < 2 {
			return invalid(hostapi.FieldProblem("size", "must be at least 2"))
		}
		if !slices.Contains(methods, request.Method) {
			return invalid(hostapi.ExchangeMethodProblem(request.Method, "use one of "+strings.Join(methods, ", ")))
		}
		digest, err := hex.DecodeString(request.Digest)
		if err != nil || len(digest) != sha256.Size {
			return invalid(hostapi.ExchangeDigestProblem)
		}
		isInline := len(request.Data) > 0
		if isInline {
			if err := hostapi.ExchangeChunkProblem(len(request.Data), ChunkSize, request.Size); err != nil {
				return invalid(err)
			}
			if int64(len(request.Data)) != request.Size {
				return invalid(hostapi.ExchangeIncomplete)
			}
			if sum := sha256.Sum256(request.Data); !bytes.Equal(sum[:], digest) {
				return invalid(hostapi.ExchangeDigestMismatch)
			}
		}
		if len(x.entries) >= 8 {
			return nil, "busy", ""
		}
		id, err := hostapi.NewUUID()
		if err != nil {
			return nil, "unavailable", ""
		}
		file, err := spool()
		if err != nil {
			return nil, "unavailable", ""
		}
		entry := &staged{directOwner: directOwner, method: request.Method, digest: hex.EncodeToString(digest), size: request.Size, input: file, done: make(chan struct{}), receipt: Receipt{ID: id, State: "staging", PageLimit: PageSize}}
		if isInline {
			if _, err := file.Write(request.Data); err != nil {
				file.Close()
				return nil, "unavailable", ""
			}
			if _, err := file.Seek(0, io.SeekStart); err != nil {
				file.Close()
				return nil, "unavailable", ""
			}
			entry.receipt.Received = request.Size
			entry.receipt.State = "running"
			go x.run(entry, run)
			*inline = entry
		}
		entry.timer = time.AfterFunc(Lifetime, func() { x.expire(id) })
		x.entries[id] = entry
		return entry.receipt, "", ""
	}
	if err := hostapi.ExchangeBeginOnlyFields(request.Method, request.Size != 0, request.Digest); err != nil {
		return invalid(err)
	}
	entry := x.entries[request.ID]
	if entry == nil || entry.directOwner != directOwner {
		return nil, "missing_operation", ""
	}
	entry.timer.Reset(Lifetime)
	switch operation {
	case "append":
		if entry.receipt.State != "staging" {
			return invalid(hostapi.ExchangeNotStaging)
		}
		if request.Offset != entry.receipt.Received {
			return invalid(hostapi.FieldProblem("offset", fmt.Sprintf("must equal the received byte count %d", entry.receipt.Received)))
		}
		if err := hostapi.ExchangeChunkProblem(len(request.Data), ChunkSize, entry.size-request.Offset); err != nil {
			return invalid(err)
		}
		n, err := entry.input.Write(request.Data)
		if err != nil {
			return nil, "unavailable", ""
		}
		entry.receipt.Received += int64(n)
	case "submit":
		if err := hostapi.ExchangeUnexpectedChunk("submit", request.Offset, len(request.Data)); err != nil {
			return invalid(err)
		}
		if entry.receipt.State == "staging" {
			if entry.receipt.Received != entry.size {
				return invalid(hostapi.ExchangeIncomplete)
			}
			if _, err := entry.input.Seek(0, io.SeekStart); err != nil {
				return nil, "unavailable", ""
			}
			digest := sha256.New()
			if _, err := io.Copy(digest, entry.input); err != nil {
				return nil, "unavailable", ""
			}
			if hex.EncodeToString(digest.Sum(nil)) != entry.digest {
				return invalid(hostapi.ExchangeDigestMismatch)
			}
			if _, err := entry.input.Seek(0, io.SeekStart); err != nil {
				return nil, "unavailable", ""
			}
			entry.receipt.State = "running"
			go x.run(entry, run)
		}
	case "status":
		if err := hostapi.ExchangeUnexpectedChunk("status", request.Offset, len(request.Data)); err != nil {
			return invalid(err)
		}
	case "page":
		if err := hostapi.ExchangePageProblem(len(request.Data), entry.receipt.State, entry.receipt.Error, request.Offset, entry.receipt.Size); err != nil {
			return invalid(err)
		}
		pageSize := int64(ChunkSize)
		if request.PageSize > 0 {
			pageSize = min(request.PageSize, PageSize)
		}
		data := make([]byte, min(pageSize, entry.receipt.Size-request.Offset))
		if _, err := entry.output.ReadAt(data, request.Offset); err != nil && err != io.EOF {
			return nil, "unavailable", ""
		}
		return struct {
			ID     string `json:"id"`
			Offset int64  `json:"offset"`
			Data   []byte `json:"data"`
			Size   int64  `json:"size"`
		}{request.ID, request.Offset, data, entry.receipt.Size}, "", ""
	case "release":
		if err := hostapi.ExchangeUnexpectedChunk("release", request.Offset, len(request.Data)); err != nil {
			return invalid(err)
		}
		if entry.receipt.State == "running" {
			return invalid(hostapi.ExchangeRunning)
		}
		receipt := entry.receipt
		x.remove(request.ID)
		return receipt, "", ""
	default:
		return nil, "unsupported_method", ""
	}
	return entry.receipt, "", ""
}
func (x *Exchanges) run(entry *staged, operation runner) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()
	output, err := spool()
	revision, code := uint64(0), "unavailable"
	size := int64(0)
	if err == nil {
		revision, code = operation(ctx, entry.method, entry.input, output, entry.receipt.ID)
		if info, err := output.Stat(); err == nil {
			size = info.Size()
		} else {
			code = "unavailable"
		}
	}
	x.mu.Lock()
	defer x.mu.Unlock()
	entry.input.Close()
	entry.input = nil
	entry.output = output
	entry.receipt.State, entry.receipt.Error, entry.receipt.Size, entry.receipt.Revision = "completed", code, size, revision
	entry.timer.Reset(Lifetime)
	close(entry.done)
}

// Len and Clear are for tests.
func (x *Exchanges) Len() int {
	x.mu.Lock()
	defer x.mu.Unlock()
	return len(x.entries)
}
func (x *Exchanges) Clear() {
	x.mu.Lock()
	defer x.mu.Unlock()
	for id := range x.entries {
		x.remove(id)
	}
}
