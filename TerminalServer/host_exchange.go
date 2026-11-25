package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"os"
	"slices"
	"sync"
	"time"
)

const hostExchangeChunkSize = 32 * 1024
const hostExchangeLifetime = 10 * time.Minute

type hostExchanges struct {
	mu      sync.Mutex
	entries map[string]*stagedHostExchange
}
type hostExchangeOperation func(context.Context, string, io.Reader, io.Writer, string) (uint64, string)

type stagedHostExchange struct {
	directOwner    bool
	method, digest string
	size           int64
	input, output  *os.File
	receipt        hostExchangeReceipt
	timer          *time.Timer
}
type hostExchangeReceipt struct {
	ID       string `json:"id"`
	State    string `json:"state"`
	Received int64  `json:"received"`
	Size     int64  `json:"size"`
	Revision uint64 `json:"revision"`
	Error    string `json:"error,omitempty"`
}
type hostExchangeRequest struct {
	ID     string `json:"id,omitempty"`
	Method string `json:"method,omitempty"`
	Size   int64  `json:"size,omitempty"`
	Digest string `json:"digest,omitempty"`
	Offset int64  `json:"offset,omitempty"`
	Data   []byte `json:"data,omitempty"`
}

func newHostExchanges() *hostExchanges {
	return &hostExchanges{entries: make(map[string]*stagedHostExchange)}
}
func hostExchangeSpool() (*os.File, error) {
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
func (x *hostExchanges) remove(id string) {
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
func (x *hostExchanges) expire(id string) {
	x.mu.Lock()
	defer x.mu.Unlock()
	if entry := x.entries[id]; entry != nil {
		if entry.receipt.State == "running" {
			entry.timer.Reset(hostExchangeLifetime)
		} else {
			x.remove(id)
		}
	}
}
func (x *hostExchanges) execute(operation string, payload json.RawMessage, directOwner bool, methods []string, run hostExchangeOperation) (any, string) {
	var request hostExchangeRequest
	if decodeSSHRequest(payload, &request) != nil {
		return nil, "invalid_request"
	}
	x.mu.Lock()
	defer x.mu.Unlock()
	if operation == "begin" {
		if request.ID != "" || request.Offset != 0 || len(request.Data) != 0 || request.Size < 2 {
			return nil, "invalid_request"
		}
		if !slices.Contains(methods, request.Method) {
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
		file, err := hostExchangeSpool()
		if err != nil {
			return nil, "unavailable"
		}
		entry := &stagedHostExchange{directOwner: directOwner, method: request.Method, digest: hex.EncodeToString(digest), size: request.Size, input: file, receipt: hostExchangeReceipt{ID: id, State: "staging"}}
		entry.timer = time.AfterFunc(hostExchangeLifetime, func() { x.expire(id) })
		x.entries[id] = entry
		return entry.receipt, ""
	}
	if request.Method != "" || request.Size != 0 || request.Digest != "" {
		return nil, "invalid_request"
	}
	entry := x.entries[request.ID]
	if entry == nil || entry.directOwner != directOwner {
		return nil, "missing_operation"
	}
	entry.timer.Reset(hostExchangeLifetime)
	switch operation {
	case "append":
		if entry.receipt.State != "staging" || request.Offset != entry.receipt.Received || len(request.Data) == 0 || len(request.Data) > hostExchangeChunkSize || int64(len(request.Data)) > entry.size-request.Offset {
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
			go x.run(entry, run)
		}
	case "status":
		if request.Offset != 0 || len(request.Data) != 0 {
			return nil, "invalid_request"
		}
	case "page":
		if len(request.Data) != 0 || entry.receipt.State != "completed" || entry.receipt.Error != "" || request.Offset < 0 || request.Offset > entry.receipt.Size {
			return nil, "invalid_request"
		}
		data := make([]byte, min(int64(hostExchangeChunkSize), entry.receipt.Size-request.Offset))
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
func (x *hostExchanges) run(entry *stagedHostExchange, operation hostExchangeOperation) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()
	output, err := hostExchangeSpool()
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
	entry.timer.Reset(hostExchangeLifetime)
}
