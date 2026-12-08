package server

import (
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"ibudo-terminal-server/internal/exchange"
	"ibudo-terminal-server/internal/hostapi"
)

const (
	hostPasteRootName = "ibudo-paste"
	hostPasteMarker   = ".ibudo-paste-sealed"
	hostPasteKeep     = 24 * time.Hour
	hostPasteMaxBytes = 256 << 20
	hostPastePNGMax   = 64 << 20
	hostPasteMaxFiles = 32
)

type hostPasteBatch struct {
	id          string
	term        *terminal
	directOwner bool
	png         bool
	count       int
	info        os.FileInfo
	active      int
	files       int
	bytes       int64
	sealed      bool
}

type hostPasteReceipt struct {
	ID        string `json:"id"`
	State     string `json:"state"`
	Directory string `json:"directory,omitempty"`
}

func (h *hostServices) executePaste(ctx context.Context, op string, payload json.RawMessage) (any, string) {
	x := &h.uploads
	x.mu.Lock()
	defer x.mu.Unlock()
	if op == "begin" {
		req, ok := decodeUpload[struct {
			TerminalID, Kind string
			Count            int
		}](payload)
		if !ok || !hostapi.ValidTerminalID(req.TerminalID) || (req.Kind != "png" && req.Kind != "files") {
			return nil, "invalid_request"
		}
		if req.Count < 1 || req.Count > hostPasteMaxFiles || (req.Kind == "png" && req.Count != 1) {
			return nil, "paste_limit"
		}
		return h.beginPaste(req.TerminalID, req.Kind == "png", req.Count, directOwnerGUI(ctx))
	}

	req, ok := decodeUpload[struct{ ID, Disposition string }](payload)
	if !ok || !hostapi.ValidUUID(req.ID) || (req.Disposition != "keep" && req.Disposition != "abort") {
		return nil, "invalid_request"
	}
	batch := x.paste[req.ID]
	if batch == nil {
		if req.Disposition == "abort" {
			return hostPasteReceipt{ID: req.ID, State: "aborted"}, ""
		}
		return nil, "missing_stage"
	}
	if batch.directOwner != directOwnerGUI(ctx) {
		return nil, "missing_stage"
	}
	root, err := openHostPasteRoot(false)
	if err != nil {
		return nil, "invalid_destination"
	}
	defer root.Close()

	if req.Disposition == "abort" {
		if code := x.removePaste(root, batch); code != "" {
			return nil, code
		}
		return hostPasteReceipt{ID: req.ID, State: "aborted"}, ""
	}
	folder, err := batch.open(root)
	if err != nil {
		return nil, "missing_stage"
	}
	defer folder.Close()
	if !batch.sealed {
		if batch.active != 0 || batch.files != batch.count {
			return nil, "incomplete"
		}
		term, unlock := h.owner.lockUploadTerminal(batch.term.id, batch.term)
		if term == nil {
			return nil, "terminal_unavailable"
		}
		defer unlock()
		marker, err := folder.OpenFile(hostPasteMarker, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
		if err != nil {
			return nil, "write_failed"
		}
		marker.Close()
		now := time.Now()
		if err := folder.Chtimes(".", now, now); err != nil {
			_ = folder.Remove(hostPasteMarker)
			return nil, "write_failed"
		}
		batch.sealed = true
		batch.term = nil
	}
	return hostPasteReceipt{ID: req.ID, State: "sealed"}, ""
}

// Caller holds the upload lock so sweeps and staging writes cannot overlap.
func (h *hostServices) beginPaste(terminalID string, png bool, count int, directOwner bool) (any, string) {
	term, unlock := h.owner.lockUploadTerminal(terminalID, nil)
	if term == nil {
		return nil, "terminal_unavailable"
	}
	unlock()

	root, err := openHostPasteRoot(true)
	if err != nil {
		return nil, "invalid_destination"
	}
	defer root.Close()
	x := &h.uploads
	x.sweepPaste(root)
	id, err := hostapi.NewUUID()
	if err != nil {
		return nil, "unavailable"
	}
	if err := root.Mkdir(id, 0700); err != nil {
		return nil, "write_failed"
	}
	info, err := root.Lstat(id)
	if err != nil {
		_ = root.Remove(id)
		return nil, "write_failed"
	}
	if x.paste == nil {
		x.paste = make(map[string]*hostPasteBatch)
	}
	x.paste[id] = &hostPasteBatch{id: id, term: term, directOwner: directOwner, png: png, count: count, info: info}
	return hostPasteReceipt{ID: id, State: "staging", Directory: filepath.Join(root.Name(), id)}, ""
}

func hostPasteRootPath() string {
	tmp, err := filepath.EvalSymlinks(os.TempDir())
	if err != nil || !filepath.IsAbs(tmp) {
		return ""
	}
	return filepath.Join(tmp, hostPasteRootName)
}

func insideHostPasteRoot(dir string) bool {
	root := hostPasteRootPath()
	return root != "" && (dir == root || strings.HasPrefix(dir, root+string(os.PathSeparator)))
}

func openHostPasteRoot(create bool) (*os.Root, error) {
	path := hostPasteRootPath()
	if path == "" {
		return nil, os.ErrInvalid
	}
	if create {
		if err := os.Mkdir(path, 0700); err != nil && !errors.Is(err, os.ErrExist) {
			return nil, err
		}
	}
	info, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	stat, ok := info.Sys().(*syscall.Stat_t)
	if !info.IsDir() || info.Mode().Perm() != 0700 || !ok || stat.Uid != uint32(os.Geteuid()) {
		return nil, os.ErrPermission
	}
	root, err := os.OpenRoot(path)
	if err != nil {
		return nil, err
	}
	pinned, err := root.Stat(".")
	if err != nil || !os.SameFile(info, pinned) {
		root.Close()
		return nil, os.ErrInvalid
	}
	return root, nil
}

func (b *hostPasteBatch) open(root *os.Root) (*os.Root, error) {
	info, err := root.Lstat(b.id)
	if err != nil {
		return nil, err
	}
	if !os.SameFile(info, b.info) {
		return nil, os.ErrInvalid
	}
	folder, err := root.OpenRoot(b.id)
	if err != nil {
		return nil, err
	}
	pinned, err := folder.Stat(".")
	if err != nil || !os.SameFile(b.info, pinned) {
		folder.Close()
		return nil, os.ErrInvalid
	}
	return folder, nil
}

func (x *hostUploads) openStagedUpload(
	req uploadBegin, term *terminal, directOwner bool,
) (*hostPasteBatch, *os.Root, string) {
	batch := x.paste[req.StageID]
	if batch == nil || batch.sealed || batch.term != term || batch.directOwner != directOwner {
		return nil, nil, "missing_stage"
	}
	if batch.files >= batch.count || *req.Size > hostPasteMaxBytes-batch.bytes ||
		(batch.png && (req.Name != "image.png" || *req.Size > hostPastePNGMax)) {
		return nil, nil, "paste_limit"
	}
	root, err := openHostPasteRoot(false)
	if err != nil {
		return nil, nil, "missing_stage"
	}
	defer root.Close()
	folder, err := batch.open(root)
	if err != nil {
		return nil, nil, "missing_stage"
	}
	return batch, folder, ""
}

func (x *hostUploads) removePaste(root *os.Root, batch *hostPasteBatch) string {
	for _, upload := range x.active {
		if upload.stage == batch {
			x.finish(upload, "cancelled", "")
		}
	}
	info, err := root.Lstat(batch.id)
	if err == nil && !os.SameFile(batch.info, info) {
		return "stale_destination"
	}
	if err == nil {
		err = root.RemoveAll(batch.id)
	}
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return "write_failed"
	}
	delete(x.paste, batch.id)
	return ""
}

func (x *hostUploads) sweepPasteAtStartup() {
	x.mu.Lock()
	defer x.mu.Unlock()
	root, err := openHostPasteRoot(false)
	if err != nil {
		return
	}
	defer root.Close()
	x.sweepPaste(root)
}

func (x *hostUploads) sweepPaste(root *os.Root) {
	entries, err := fs.ReadDir(root.FS(), ".")
	if err != nil {
		return
	}
	now := time.Now()
	for _, entry := range entries {
		id := entry.Name()
		if !hostapi.ValidUUID(id) || !entry.IsDir() {
			continue
		}
		info, err := entry.Info()
		if err != nil || now.Sub(info.ModTime()) <= exchange.Lifetime {
			continue
		}
		marker, err := root.Lstat(filepath.Join(id, hostPasteMarker))
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			continue
		}
		if marker != nil && marker.Mode().IsRegular() && now.Sub(info.ModTime()) <= hostPasteKeep {
			continue
		}
		if batch := x.paste[id]; batch != nil {
			_ = x.removePaste(root, batch)
		} else {
			_ = root.RemoveAll(id)
		}
	}
}
