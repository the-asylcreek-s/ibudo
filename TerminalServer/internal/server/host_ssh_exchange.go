package server

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"sync"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

const sshExchangeChunk = 32 * 1024
const sshExchangeRequestLimit = 16*1024*1024 + 8192
const sshExchangeResultLimit = 256 * 1024 * 1024
const sshExchangeLifetime = 10 * time.Minute
const sshExchangeInlineWait = 150 * time.Millisecond

// IDs are issued by the server. Expired or released IDs can never recreate an
// operation, so a lost submit reply is resolved through status, never replay.
type sshExchanges struct {
	mu      sync.Mutex
	entries map[string]*sshExchange
}
type sshExchange struct {
	id, method, digest string
	size               int
	input              []byte
	output             *os.File
	receipt            sshExchangeReceipt
	timer              *time.Timer
	done               chan struct{}
}
type sshExchangeReceipt struct {
	ID                      string `json:"id"`
	State                   string `json:"state"`
	Received                int    `json:"received"`
	Size                    int64  `json:"size"`
	Revision                uint64 `json:"revision"`
	Error                   string `json:"error,omitempty"`
	ConfirmationOperationID string `json:"confirmationOperationID,omitempty"`
}
type sshExchangeRequest struct {
	ID     string `json:"id,omitempty"`
	Method string `json:"method,omitempty"`
	Size   int    `json:"size,omitempty"`
	Digest string `json:"digest,omitempty"`
	Offset int    `json:"offset,omitempty"`
	Data   []byte `json:"data,omitempty"`
}

func newSSHExchanges() *sshExchanges { return &sshExchanges{entries: make(map[string]*sshExchange)} }

func (x *sshExchanges) expire(id string) {
	x.mu.Lock()
	defer x.mu.Unlock()
	entry := x.entries[id]
	if entry == nil {
		return
	}
	if entry.receipt.State == "running" {
		entry.timer.Reset(sshExchangeLifetime)
		return
	}
	if entry.output != nil {
		entry.output.Close()
	}
	delete(x.entries, id)
}

// detail explains an invalid_request by field or inner method name only. It is
// returned to the caller and never stored in a receipt.
func (h *hostServices) executeSSHExchange(ctx context.Context, method string, payload json.RawMessage) (result any, code, detail string) {
	invalid := func(err error) (any, string, string) { return nil, "invalid_request", hostapi.RequestErrorDetail(err) }
	var request sshExchangeRequest
	if err := hostapi.Decode(payload, &request); err != nil {
		return invalid(err)
	}
	x := h.sshExchanges
	x.mu.Lock()
	defer x.mu.Unlock()
	if method == "ssh.exchange.begin" {
		if request.ID != "" {
			return invalid(hostapi.FieldProblem("id", "is not allowed on begin"))
		}
		if err := hostapi.ExchangeUnexpectedChunk("begin", int64(request.Offset), len(request.Data)); err != nil {
			return invalid(err)
		}
		if request.Size < 2 {
			return invalid(hostapi.FieldProblem("size", "must be at least 2"))
		}
		if request.Size > sshExchangeRequestLimit {
			return invalid(hostapi.FieldProblem("size", fmt.Sprintf("exceeds the %d-byte limit", sshExchangeRequestLimit)))
		}
		if !sshExchangeMethod(request.Method) {
			return invalid(hostapi.ExchangeMethodProblem(request.Method, "use the full method name, such as \"ssh.close\""))
		}
		if request.Method == "github.mutation.begin" {
			if h.githubMutator() == nil {
				return invalid(hostapi.ExchangeMethodProblem(request.Method, "this server has no GitHub mutator"))
			}
			if request.Size > hostapi.PayloadLimit {
				return invalid(hostapi.FieldProblem("size", fmt.Sprintf("exceeds the %d-byte limit for this method", hostapi.PayloadLimit)))
			}
		}
		if sshCredentialExchangeMethod(request.Method) && !directOwnerGUI(ctx) {
			return nil, "local_owner_required", ""
		}
		digest, err := hex.DecodeString(request.Digest)
		if err != nil || len(digest) != sha256.Size {
			return invalid(hostapi.ExchangeDigestProblem)
		}
		if len(x.entries) >= maxOpenTransfers {
			return nil, "busy", ""
		}
		id, err := hostapi.NewUUID()
		if err != nil {
			return nil, "unavailable", ""
		}
		entry := &sshExchange{
			id: id, method: request.Method, size: request.Size, digest: hex.EncodeToString(digest),
			receipt: sshExchangeReceipt{ID: id, State: "staging"}, done: make(chan struct{}),
		}
		entry.timer = time.AfterFunc(sshExchangeLifetime, func() { x.expire(id) })
		x.entries[id] = entry
		return entry.receipt, "", ""
	}
	if err := hostapi.ExchangeBeginOnlyFields(request.Method, request.Size != 0, request.Digest); err != nil {
		return invalid(err)
	}
	entry := x.entries[request.ID]
	if entry == nil {
		return nil, "missing_operation", ""
	}
	ownerOnly := sshCredentialExchangeMethod(entry.method)
	if ownerOnly && !directOwnerGUI(ctx) {
		return nil, "local_owner_required", ""
	}
	entry.timer.Reset(sshExchangeLifetime)
	switch method {
	case "ssh.exchange.append":
		if entry.receipt.State != "staging" {
			return invalid(hostapi.ExchangeNotStaging)
		}
		if request.Offset < 0 || request.Offset > len(entry.input) {
			return invalid(hostapi.FieldProblem("offset", fmt.Sprintf("must be between 0 and the received byte count %d", len(entry.input))))
		}
		if err := hostapi.ExchangeChunkProblem(len(request.Data), sshExchangeChunk, int64(entry.size-request.Offset)); err != nil {
			return invalid(err)
		}
		end := request.Offset + len(request.Data)
		if request.Offset < len(entry.input) {
			if end > len(entry.input) || string(entry.input[request.Offset:end]) != string(request.Data) {
				return invalid(hostapi.FieldProblem("data", "does not match the bytes already received at this offset"))
			}
		} else {
			entry.input = append(entry.input, request.Data...)
		}
		entry.receipt.Received = len(entry.input)
	case "ssh.exchange.submit":
		if err := hostapi.ExchangeUnexpectedChunk("submit", int64(request.Offset), len(request.Data)); err != nil {
			return invalid(err)
		}
		if entry.receipt.State == "staging" {
			if len(entry.input) != entry.size {
				return invalid(hostapi.ExchangeIncomplete)
			}
			if digest := sha256.Sum256(entry.input); hex.EncodeToString(digest[:]) != entry.digest {
				return invalid(hostapi.ExchangeDigestMismatch)
			}
			entry.receipt.State = "running"
			entry.receipt.Revision = h.currentRevision()
			if ownerOnly {
				// Credential cleanup can follow a failed submission. Keep the
				// metadata transaction tied to the authorized request lifetime.
				x.mu.Unlock()
				func() {
					defer x.mu.Lock()
					h.runSSHExchange(ctx, entry)
				}()
			} else {
				go h.runSSHExchange(context.Background(), entry)
			}
		}
		if !ownerOnly && entry.receipt.State == "running" {
			done := entry.done
			x.mu.Unlock()
			timer := time.NewTimer(sshExchangeInlineWait)
			select {
			case <-done:
			case <-ctx.Done():
			case <-timer.C:
			}
			timer.Stop()
			x.mu.Lock()
		}
	case "ssh.exchange.status":
		if err := hostapi.ExchangeUnexpectedChunk("status", int64(request.Offset), len(request.Data)); err != nil {
			return invalid(err)
		}
	case "ssh.exchange.page":
		if err := hostapi.ExchangePageProblem(len(request.Data), entry.receipt.State, entry.receipt.Error, int64(request.Offset), entry.receipt.Size); err != nil {
			return invalid(err)
		}
		data := make([]byte, min(int64(sshExchangeChunk), entry.receipt.Size-int64(request.Offset)))
		if _, err := entry.output.ReadAt(data, int64(request.Offset)); err != nil && err != io.EOF {
			return nil, "unavailable", ""
		}
		return struct {
			ID     string `json:"id"`
			Offset int    `json:"offset"`
			Data   []byte `json:"data"`
			Size   int64  `json:"size"`
		}{entry.id, request.Offset, data, entry.receipt.Size}, "", ""
	case "ssh.exchange.release":
		if err := hostapi.ExchangeUnexpectedChunk("release", int64(request.Offset), len(request.Data)); err != nil {
			return invalid(err)
		}
		if entry.receipt.State == "running" {
			return invalid(hostapi.ExchangeRunning)
		}
		entry.timer.Stop()
		if entry.output != nil {
			entry.output.Close()
		}
		delete(x.entries, entry.id)
	default:
		return nil, "unsupported_method", ""
	}
	return entry.receipt, "", ""
}

func sshExchangeMethod(method string) bool {
	if sshCredentialExchangeMethod(method) {
		return true
	}
	switch method {
	case "ssh.paste.create", "ssh.paste.cleanup", "ssh.paste.release", "github.mutation.begin":
		return true
	case "ssh.tools.action", "ssh.copy.begin", "ssh.upload.home", "ssh.upload.begin", "ssh.files.request", "ssh.disconnect", "ssh.close", "ssh.import.preview", "ssh.import.commit", "ssh.profiles.list", "ssh.profiles.read", "ssh.profiles.create", "ssh.profiles.update", "ssh.profiles.favorite", "ssh.profiles.duplicate", "ssh.profiles.delete", "ssh.profiles.recovery", "ssh.profiles.invalidDeletionToken", "ssh.profiles.recover", "ssh.profiles.deleteInvalid":
		return true
	default:
		return false
	}
}

func sshCredentialExchangeMethod(method string) bool {
	switch method {
	case "ssh.credentials.profile", "ssh.credentials.create", "ssh.credentials.update", "ssh.credentials.unlink":
		return true
	default:
		return false
	}
}

func (h *hostServices) runSSHExchange(parent context.Context, entry *sshExchange) {
	started := time.Now()
	ctx, cancel := context.WithTimeout(parent, 30*time.Second)
	defer cancel()
	file, err := os.CreateTemp("", "ibudo-ssh-exchange-*")
	code := ""
	var size int64
	if err != nil {
		code = "unavailable"
	} else {
		// The spool is private and anonymous. Process exit closes it without leaving
		// profile data or large artifacts behind, including after a crash.
		if err = os.Remove(file.Name()); err != nil {
			file.Close()
			file = nil
			code = "unavailable"
		} else {
			writer := &sshResultWriter{writer: file, remaining: sshExchangeResultLimit}
			if entry.method == "ssh.profiles.list" {
				code = h.writeSSHProfileList(ctx, entry.input, writer)
			} else {
				var result any
				if entry.method == "ssh.paste.create" || entry.method == "ssh.paste.cleanup" || entry.method == "ssh.paste.release" {
					result, code = h.executeSSHPaste(ctx, entry.method, entry.input)
				} else if entry.method == "ssh.tools.action" {
					result, code = h.executeSSHTools(ctx, entry.method, entry.input)
				} else if entry.method == "ssh.copy.begin" {
					result, code = h.beginSSHCopy(ctx, entry.input)
				} else if entry.method == "ssh.upload.home" {
					result, code = h.sshUploadHome(ctx, entry.input)
				} else if entry.method == "ssh.upload.begin" {
					result, code = h.beginSSHUpload(entry.input)
				} else if entry.method == "ssh.files.request" {
					result, code = h.executeSSHFiles(ctx, entry.input)
				} else if entry.method == "ssh.disconnect" || entry.method == "ssh.close" {
					result, code = h.executeSSHConnections(ctx, entry.method, entry.input)
				} else if entry.method == "ssh.import.preview" || entry.method == "ssh.import.commit" {
					result, code = h.executeSSHImport(ctx, entry.method, entry.input, entry.id)
				} else if entry.method == "github.mutation.begin" {
					result, code = h.githubExecute(ctx, entry.method, entry.input)
				} else if sshCredentialExchangeMethod(entry.method) {
					result, code = h.executeSSHCredentials(ctx, entry.method, entry.input)
				} else {
					result, code = h.executeSSHProfiles(ctx, entry.method, entry.input)
				}
				if code == "" && json.NewEncoder(writer).Encode(result) != nil {
					code = "too_large"
				}
			}
			size = sshExchangeResultLimit - writer.remaining
		}
	}
	if code != "" && (entry.method == "ssh.files.request" || entry.method == "ssh.tools.action") {
		h.trace.ServiceFailure(hostapi.Request{ID: entry.id, Method: entry.method}, code, time.Since(started))
	}
	revision := entry.receipt.Revision
	if (sshCredentialExchangeMethod(entry.method) && entry.method != "ssh.credentials.profile") || sshProfileMethodMutates(entry.method) || entry.method == "ssh.import.commit" || entry.method == "ssh.disconnect" || entry.method == "ssh.close" {
		revision = h.currentRevision()
	}
	x := h.sshExchanges
	x.mu.Lock()
	defer x.mu.Unlock()
	entry.input = nil
	entry.output = file
	entry.receipt.State, entry.receipt.Error, entry.receipt.Size, entry.receipt.Revision = "completed", code, size, revision
	entry.timer.Reset(sshExchangeLifetime)
	close(entry.done)
}

type sshResultWriter struct {
	writer    io.Writer
	remaining int64
}

func (w *sshResultWriter) Write(p []byte) (int, error) {
	if int64(len(p)) > w.remaining {
		return 0, io.ErrShortWrite
	}
	n, err := w.writer.Write(p)
	w.remaining -= int64(n)
	return n, err
}
