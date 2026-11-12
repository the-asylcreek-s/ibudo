package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"os"
	"strings"
	"sync"
	"time"
)

const snippetChunkSize = 32 * 1024
const snippetExchangeLifetime = 10 * time.Minute

type snippetExchanges struct {
	mu      sync.Mutex
	entries map[string]*snippetExchange
}
type snippetExchange struct {
	method, digest string
	size           int64
	input, output  *os.File
	receipt        snippetReceipt
	timer          *time.Timer
}
type snippetReceipt struct {
	ID       string `json:"id"`
	State    string `json:"state"`
	Received int64  `json:"received"`
	Size     int64  `json:"size"`
	Revision uint64 `json:"revision"`
	Error    string `json:"error,omitempty"`
}
type snippetExchangeRequest struct {
	ID     string `json:"id,omitempty"`
	Method string `json:"method,omitempty"`
	Size   int64  `json:"size,omitempty"`
	Digest string `json:"digest,omitempty"`
	Offset int64  `json:"offset,omitempty"`
	Data   []byte `json:"data,omitempty"`
}

func newSnippetExchanges() *snippetExchanges {
	return &snippetExchanges{entries: make(map[string]*snippetExchange)}
}
func snippetSpool() (*os.File, error) {
	file, err := os.CreateTemp("", "ibudo-snippets-*")
	if err != nil {
		return nil, err
	}
	if err = os.Remove(file.Name()); err != nil {
		file.Close()
		return nil, err
	}
	return file, nil
}
func (x *snippetExchanges) remove(id string) {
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
func (x *snippetExchanges) expire(id string) {
	x.mu.Lock()
	defer x.mu.Unlock()
	if entry := x.entries[id]; entry != nil {
		if entry.receipt.State == "running" {
			entry.timer.Reset(snippetExchangeLifetime)
		} else {
			x.remove(id)
		}
	}
}
func (h *hostServices) executeSnippetExchange(method string, payload json.RawMessage) (any, string) {
	var request snippetExchangeRequest
	if decodeSSHRequest(payload, &request) != nil {
		return nil, "invalid_request"
	}
	x := h.snippets
	x.mu.Lock()
	defer x.mu.Unlock()
	operation := strings.TrimPrefix(method, "snippets.exchange.")
	if operation == "begin" {
		if request.ID != "" || request.Offset != 0 || len(request.Data) != 0 || request.Size < 2 {
			return nil, "invalid_request"
		}
		switch request.Method {
		case "list", "read", "create", "update", "delete":
		default:
			return nil, "invalid_request"
		}
		digest, err := hex.DecodeString(request.Digest)
		if err != nil || len(digest) != sha256.Size {
			return nil, "invalid_request"
		}
		if len(x.entries) >= 8 {
			return nil, "busy"
		}
		id, err := sshNewUUID()
		if err != nil {
			return nil, "unavailable"
		}
		file, err := snippetSpool()
		if err != nil {
			return nil, "unavailable"
		}
		entry := &snippetExchange{method: request.Method, digest: hex.EncodeToString(digest), size: request.Size, input: file, receipt: snippetReceipt{ID: id, State: "staging"}}
		entry.timer = time.AfterFunc(snippetExchangeLifetime, func() { x.expire(id) })
		x.entries[id] = entry
		return entry.receipt, ""
	}
	if request.Method != "" || request.Size != 0 || request.Digest != "" {
		return nil, "invalid_request"
	}
	entry := x.entries[request.ID]
	if entry == nil {
		return nil, "missing_operation"
	}
	entry.timer.Reset(snippetExchangeLifetime)
	switch operation {
	case "append":
		if entry.receipt.State != "staging" || request.Offset != entry.receipt.Received || len(request.Data) == 0 || len(request.Data) > snippetChunkSize || int64(len(request.Data)) > entry.size-request.Offset {
			return nil, "invalid_request"
		}
		n, err := entry.input.Write(request.Data)
		if err != nil {
			return nil, "unavailable"
		}
		entry.receipt.Received += int64(n)
	case "submit":
		if request.Offset != 0 || len(request.Data) != 0 {
			return nil, "invalid_request"
		}
		if entry.receipt.State == "staging" {
			if entry.receipt.Received != entry.size {
				return nil, "invalid_request"
			}
			if _, err := entry.input.Seek(0, io.SeekStart); err != nil {
				return nil, "unavailable"
			}
			digest := sha256.New()
			if _, err := io.Copy(digest, entry.input); err != nil {
				return nil, "unavailable"
			}
			if hex.EncodeToString(digest.Sum(nil)) != entry.digest {
				return nil, "invalid_request"
			}
			if _, err := entry.input.Seek(0, io.SeekStart); err != nil {
				return nil, "unavailable"
			}
			entry.receipt.State = "running"
			go h.runSnippetExchange(entry)
		}
	case "status":
		if request.Offset != 0 || len(request.Data) != 0 {
			return nil, "invalid_request"
		}
	case "page":
		if len(request.Data) != 0 || entry.receipt.State != "completed" || entry.receipt.Error != "" || request.Offset < 0 || request.Offset > entry.receipt.Size {
			return nil, "invalid_request"
		}
		data := make([]byte, min(int64(snippetChunkSize), entry.receipt.Size-request.Offset))
		if _, err := entry.output.ReadAt(data, request.Offset); err != nil && err != io.EOF {
			return nil, "unavailable"
		}
		return struct {
			ID     string `json:"id"`
			Offset int64  `json:"offset"`
			Data   []byte `json:"data"`
			Size   int64  `json:"size"`
		}{request.ID, request.Offset, data, entry.receipt.Size}, ""
	case "release":
		if request.Offset != 0 || len(request.Data) != 0 || entry.receipt.State == "running" {
			return nil, "invalid_request"
		}
		receipt := entry.receipt
		x.remove(request.ID)
		return receipt, ""
	default:
		return nil, "unsupported_method"
	}
	return entry.receipt, ""
}
func (h *hostServices) runSnippetExchange(entry *snippetExchange) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()
	output, err := snippetSpool()
	revision, code := uint64(0), "unavailable"
	size := int64(0)
	if err == nil {
		revision, code = h.writeSnippetOperation(ctx, entry.method, entry.input, output, entry.receipt.ID)
		if info, err := output.Stat(); err == nil {
			size = info.Size()
		} else {
			code = "unavailable"
		}
	}
	x := h.snippets
	x.mu.Lock()
	defer x.mu.Unlock()
	entry.input.Close()
	entry.input = nil
	entry.output = output
	entry.receipt.State, entry.receipt.Error, entry.receipt.Size, entry.receipt.Revision = "completed", code, size, revision
	entry.timer.Reset(snippetExchangeLifetime)
}
