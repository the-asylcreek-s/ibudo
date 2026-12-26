package server

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"hash"
	"log"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode"
	"unicode/utf8"

	"ibudo-terminal-server/internal/exchange"
	"ibudo-terminal-server/internal/hostapi"
)

const (
	hostUploadMaxSize     = 1 << 30
	hostUploadChunkSize   = 1 << 20
	hostUploadMaxReceipts = 128
)

// maxOpenTransfers limits the uploads of this server, those of one SSH connection, and the SSH
// exchanges. The app copies four files at once, and a lost link leaves theirs open until they expire.
const maxOpenTransfers = 32

var hostUploadMethods = []string{
	"files.upload.destination", "files.upload.begin", "files.upload.beginHost", "files.upload.append", "files.upload.commit",
	"files.upload.status", "files.upload.cancel", "files.upload.release",
}

type hostUploads struct {
	mu       sync.Mutex
	active   map[string]*hostUpload
	receipts map[string]*hostUpload
	paste    map[string]*hostPasteBatch
	stopping bool
}

type hostUpload struct {
	stage                                                   *hostPasteBatch
	term                                                    *terminal
	directOwner                                             bool
	directory, displayedDirectory, name, partial, collision string
	root                                                    *os.Root
	file                                                    *os.File
	hash                                                    hash.Hash
	timer                                                   *time.Timer
	touched                                                 time.Time
	receipt                                                 uploadReceipt
}

type uploadReceipt struct {
	ID       string `json:"id"`
	State    string `json:"state"`
	Size     int64  `json:"size"`
	Received int64  `json:"received"`
	Path     string `json:"path,omitempty"`
	Error    string `json:"error,omitempty"`
}

func decodeUpload[T any](payload json.RawMessage) (T, bool) {
	var input *T
	if hostapi.Decode(payload, &input) != nil || input == nil {
		var zero T
		return zero, false
	}
	return *input, true
}

func (h *hostServices) executeUpload(ctx context.Context, op string, payload json.RawMessage) (any, string) {
	switch op {
	case "destination":
		req, ok := decodeUpload[struct{ TerminalID string }](payload)
		if !ok || !hostapi.ValidTerminalID(req.TerminalID) {
			return nil, "invalid_request"
		}
		return h.owner.uploadDestination(req.TerminalID)
	case "begin":
		req, ok := decodeUpload[uploadBegin](payload)
		if !ok {
			return nil, "invalid_request"
		}
		if !hostapi.ValidTerminalID(req.TerminalID) {
			return nil, "invalid_request"
		}
		return h.beginUpload(req, directOwnerGUI(ctx))
	case "beginHost":
		req, ok := decodeUpload[hostUploadBegin](payload)
		if !ok || !filepath.IsAbs(req.Directory) {
			return nil, "invalid_request"
		}
		return h.beginUpload(uploadBegin{hostUploadBegin: req}, directOwnerGUI(ctx))
	}

	var id, digest string
	var offset int64
	var data []byte
	switch op {
	case "append":
		req, ok := decodeUpload[struct {
			ID     string
			Offset *int64
			Data   []byte
		}](payload)
		if !ok || req.Offset == nil || len(req.Data) == 0 || len(req.Data) > hostUploadChunkSize {
			return nil, "invalid_request"
		}
		id, offset, data = req.ID, *req.Offset, req.Data
	case "commit":
		req, ok := decodeUpload[struct{ ID, Digest string }](payload)
		sum, err := hex.DecodeString(req.Digest)
		if !ok || err != nil || len(sum) != sha256.Size {
			return nil, "invalid_request"
		}
		id, digest = req.ID, hex.EncodeToString(sum)
	default:
		req, ok := decodeUpload[struct{ ID string }](payload)
		if !ok {
			return nil, "invalid_request"
		}
		id = req.ID
	}
	x := &h.uploads
	x.mu.Lock()
	defer x.mu.Unlock()
	u := x.active[id]
	if u == nil {
		u = x.receipts[id]
	}
	if u == nil || u.directOwner != directOwnerGUI(ctx) {
		return nil, "missing_operation"
	}
	u.touched = time.Now()
	u.timer.Reset(exchange.Lifetime)
	switch op {
	case "status":
	case "append":
		if u.file == nil || offset != u.receipt.Received || int64(len(data)) > u.receipt.Size-offset {
			return nil, "invalid_request"
		}
		if _, err := u.file.Write(data); err != nil {
			x.finish(u, "failed", "write_failed")
			return nil, u.receipt.Error
		}
		if u.stage != nil {
			now := time.Now()
			if err := u.root.Chtimes(".", now, now); err != nil {
				x.finish(u, "failed", "write_failed")
				return nil, u.receipt.Error
			}
		}
		u.hash.Write(data)
		u.receipt.Received += int64(len(data))
	case "commit":
		if u.file != nil {
			if u.receipt.Received != u.receipt.Size {
				return nil, "incomplete"
			}
			h.commitUpload(u, digest)
		}
		if u.receipt.Error != "" {
			return nil, u.receipt.Error
		}
	case "cancel":
		if u.file != nil {
			x.finish(u, "cancelled", "")
		}
	case "release":
		x.remove(u)
	}
	return u.receipt, ""
}

type uploadBegin struct {
	TerminalID, StageID string
	hostUploadBegin
}

type hostUploadBegin struct {
	Directory, Name, Collision string
	Size                       *int64
	DestinationIdentity        *uploadDirectoryIdentity
	Executable                 bool
}

type uploadDirectoryIdentity struct {
	Device uint64 `json:"device"`
	Inode  uint64 `json:"inode"`
}

func (h *hostServices) beginUpload(req uploadBegin, directOwner bool) (any, string) {
	if !validUploadName(req.Name) || req.Size == nil ||
		*req.Size < 0 || *req.Size > hostUploadMaxSize {
		return nil, "invalid_request"
	}
	switch req.Collision {
	case "keepBoth", "skip", "replace":
	default:
		return nil, "invalid_request"
	}
	if req.StageID != "" && (req.Directory != "" || req.Collision != "keepBoth" || req.DestinationIdentity != nil) {
		return nil, "invalid_request"
	}
	x := &h.uploads
	x.mu.Lock()
	defer x.mu.Unlock()
	if x.stopping {
		return nil, "server_stopping"
	}
	if len(x.active) >= maxOpenTransfers {
		return nil, "busy"
	}
	var term *terminal
	if req.TerminalID != "" {
		var unlock func()
		term, unlock = h.owner.lockUploadTerminal(req.TerminalID, nil)
		if term == nil {
			return nil, "terminal_unavailable"
		}
		unlock()
	}

	id, err := hostapi.NewUUID()
	if err != nil {
		return nil, "unavailable"
	}
	var batch *hostPasteBatch
	var root *os.Root
	var directory string
	var destinationIdentity *uploadDirectoryIdentity
	if req.StageID != "" {
		var code string
		batch, root, code = x.openStagedUpload(req, term, directOwner)
		if code != "" {
			return nil, code
		}
		directory, req.Directory = root.Name(), root.Name()
	} else {
		// Within a batch, a folder that vanished mid-batch is the same staleness as a replaced one.
		missing := "invalid_destination"
		if req.DestinationIdentity != nil {
			missing = "stale_destination"
		}
		directory = resolveUploadDirectory(req.Directory)
		if directory == "" {
			return nil, missing
		}
		if insideHostPasteRoot(directory) {
			return nil, "invalid_destination"
		}
		root, err = os.OpenRoot(req.Directory)
		if err != nil {
			return nil, missing
		}
		info, err := root.Stat(".")
		if err != nil {
			root.Close()
			return nil, missing
		}
		stat := info.Sys().(*syscall.Stat_t)
		destinationIdentity = &uploadDirectoryIdentity{Device: uint64(stat.Dev), Inode: stat.Ino}
		if expected := req.DestinationIdentity; expected != nil && *expected != *destinationIdentity {
			root.Close()
			return nil, "stale_destination"
		}
	}
	partial := ".ibudo-upload-" + id + ".partial"
	mode := os.FileMode(0600)
	if req.Executable {
		mode = 0700
	}
	file, err := root.OpenFile(partial, os.O_WRONLY|os.O_CREATE|os.O_EXCL, mode)
	if err != nil {
		root.Close()
		return nil, "write_failed"
	}
	u := &hostUpload{stage: batch, term: term, directOwner: directOwner, directory: directory, displayedDirectory: req.Directory, name: req.Name, partial: partial,
		collision: req.Collision, root: root, file: file, hash: sha256.New(), touched: time.Now(),
		receipt: uploadReceipt{ID: id, State: "staging", Size: *req.Size}}
	if batch != nil {
		batch.active++
		batch.files++
		batch.bytes += *req.Size
	}
	if x.active == nil {
		x.active = make(map[string]*hostUpload)
	}
	x.active[id] = u
	u.timer = time.AfterFunc(exchange.Lifetime, func() {
		x.mu.Lock()
		defer x.mu.Unlock()
		if x.active[id] != u && x.receipts[id] != u {
			return
		}
		if remaining := exchange.Lifetime - time.Since(u.touched); remaining > 0 {
			u.timer.Reset(remaining)
			return
		}
		x.remove(u)
	})
	return struct {
		uploadReceipt
		DestinationIdentity *uploadDirectoryIdentity `json:"destinationIdentity,omitempty"`
	}{u.receipt, destinationIdentity}, ""
}

func validUploadName(name string) bool {
	return name != "" && name != "." && name != ".." && len(name) <= 255 && utf8.ValidString(name) &&
		!strings.ContainsRune(name, '/') && !strings.ContainsFunc(name, unicode.IsControl)
}

func (h *hostServices) commitUpload(u *hostUpload, digest string) {
	x := &h.uploads
	if hex.EncodeToString(u.hash.Sum(nil)) != digest {
		x.finish(u, "failed", "digest_mismatch")
		return
	}
	if err := u.file.Sync(); err != nil {
		x.finish(u, "failed", "write_failed")
		return
	}
	if u.term != nil {
		term, unlock := h.owner.lockUploadTerminal(u.term.id, u.term)
		if term == nil {
			x.finish(u, "failed", "terminal_unavailable")
			return
		}
		defer unlock()
	}
	pinned, pinnedErr := u.root.Stat(".")
	displayed, displayErr := os.Stat(u.displayedDirectory)
	canonical, canonicalErr := os.Stat(u.directory)
	if pinnedErr != nil || displayErr != nil || canonicalErr != nil ||
		!os.SameFile(pinned, displayed) || !os.SameFile(pinned, canonical) {
		x.finish(u, "failed", "stale_destination")
		return
	}
	name, state, code := publishHostUpload(u.root, u.partial, u.name, u.collision, u.stage != nil)
	if code != "" {
		x.finish(u, "failed", code)
		return
	}
	u.receipt.Path = filepath.Join(u.directory, name)
	x.finish(u, state, "")
}

func (u *hostUpload) cleanup(published bool) {
	if u.file == nil {
		return
	}
	var idleSince os.FileInfo
	if batch := u.stage; batch != nil {
		batch.active--
		if !published {
			batch.files--
			batch.bytes -= u.receipt.Size
		}
		idleSince, _ = u.root.Stat(".")
		u.stage = nil
	}
	u.file.Close()
	// Best effort: a destination that became read-only keeps the hidden partial.
	if err := u.root.Remove(u.partial); err != nil && !errors.Is(err, os.ErrNotExist) {
		log.Printf("upload partial left behind in %s: %v", u.directory, err)
	}
	if idleSince != nil {
		// Removing the partial is housekeeping, not activity on the paste batch.
		mtime := idleSince.ModTime()
		_ = u.root.Chtimes(".", mtime, mtime)
	}
	u.root.Close()
	u.file, u.root, u.hash = nil, nil, nil
}

// abandon removes the partial files of every active upload. Graceful shutdown calls it
// before taking the server lock, since upload commits take that lock under x.mu.
func (x *hostUploads) abandon() {
	x.mu.Lock()
	defer x.mu.Unlock()
	x.stopping = true
	for _, u := range x.active {
		x.finish(u, "failed", "server_stopping")
	}
}

func (x *hostUploads) remove(u *hostUpload) {
	u.cleanup(false)
	u.timer.Stop()
	delete(x.active, u.receipt.ID)
	delete(x.receipts, u.receipt.ID)
}

func (x *hostUploads) finish(u *hostUpload, state, code string) {
	u.cleanup(state == "published")
	delete(x.active, u.receipt.ID)
	u.receipt.State, u.receipt.Error = state, code
	u.term = nil
	if x.receipts == nil {
		x.receipts = make(map[string]*hostUpload)
	}
	if len(x.receipts) >= hostUploadMaxReceipts {
		var oldest *hostUpload
		for _, receipt := range x.receipts {
			if oldest == nil || receipt.touched.Before(oldest.touched) {
				oldest = receipt
			}
		}
		x.remove(oldest)
	}
	x.receipts[u.receipt.ID] = u
}
