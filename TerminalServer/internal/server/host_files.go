package server

import (
	"context"
	"encoding/json"
	"errors"
	"ibudo-remote/filesystem"
	"os"
	"path/filepath"
	"strings"

	"ibudo-terminal-server/internal/files"
	"ibudo-terminal-server/internal/hostapi"
)

// indexChangesReply is the wire shape of files.index.changes. A reset carries no changes: the
// client opens the index again.
type indexChangesReply struct {
	Generation string                   `json:"generation"`
	Cursor     uint64                   `json:"cursor"`
	Reset      bool                     `json:"reset"`
	Upserts    []filesystem.IndexRecord `json:"upserts"`
	Removes    []string                 `json:"removes"`
	Limited    []string                 `json:"limited"`
}

func nonNil(values []string) []string {
	if values == nil {
		return []string{}
	}
	return values
}

func (h *hostServices) executeFiles(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	var req struct {
		Root         string  `json:"root"`
		Path         string  `json:"path"`
		ShowHidden   bool    `json:"showHidden"`
		ShowNoise    bool    `json:"showNoise"`
		Count        int     `json:"count"`
		Depth        int     `json:"depth"`
		Milliseconds int     `json:"milliseconds"`
		Token        string  `json:"token"`
		Page         int     `json:"page"`
		After        *uint64 `json:"after"`
		Generation   string  `json:"generation"`
		Cursor       *uint64 `json:"cursor"`
	}
	if json.Unmarshal(payload, &req) != nil {
		return nil, "invalid_request"
	}
	switch method {
	case "files.read", "files.stat":
		var fields map[string]json.RawMessage
		if json.Unmarshal(payload, &fields) != nil {
			return nil, "invalid_request"
		}
		fields["method"], _ = json.Marshal(strings.Replace(method, "files.", "fs.", 1))
		encoded, _ := json.Marshal(fields)
		value, code := filesystem.Read(encoded)
		return json.RawMessage(value), code
	case "files.resolve":
		// Follows a link the user opened wherever it leads, so a preview can be rooted at its
		// target. Unlike the other file methods it has no root to stay inside.
		_, resolved, err := filesystem.Resolve(req.Path, req.Path)
		if err != nil {
			return nil, files.ResolveCode(err)
		}
		info, err := os.Stat(resolved)
		if err != nil {
			return nil, files.ResolveCode(err)
		}
		kind := "other"
		switch {
		case info.Mode().IsRegular():
			kind = "file"
		case info.IsDir():
			kind = "directory"
		}
		return struct {
			Path string `json:"path"`
			Kind string `json:"kind"`
		}{resolved, kind}, ""
	case "files.list":
		// The raw scan bound matches the local one. The client sorts the rows naturally and
		// caps them, so the server sends every visible entry it scanned, in as few pages as fit.
		visible, limited, code := filesystem.List(req.Root, req.Path, req.ShowHidden, req.ShowNoise)
		if code != "" {
			return nil, code
		}
		token, pages, code := files.StorePages(visible[min(512, len(visible)):], req.Root, h.identity)
		if code != "" {
			return nil, code
		}
		return struct {
			Entries any    `json:"entries"`
			Limited bool   `json:"limited"`
			Token   string `json:"token"`
			Pages   int    `json:"pages"`
		}{visible[:min(512, len(visible))], limited, token, pages}, ""
	case "files.search":
		if req.Count < 1 || req.Count > 50000 || req.Depth < 0 || req.Depth > 64 || req.Milliseconds < 1 || req.Milliseconds > 10000 {
			return nil, "invalid_request"
		}
		scan, code := filesystem.Search(ctx, req.Root, req.Count, req.Depth, req.Milliseconds)
		switch ctx.Err() {
		case context.Canceled:
			return nil, "cancelled"
		case context.DeadlineExceeded:
			return nil, "timeout"
		}
		if code != "" {
			return nil, code
		}
		token, pages, code := files.StorePages(scan.Records, req.Root, h.identity)
		if code != "" {
			return nil, code
		}
		scan.Records = nil
		return struct {
			Token   string `json:"token"`
			Pages   int    `json:"pages"`
			Summary any    `json:"summary"`
		}{token, pages, scan}, ""
	case "files.index.open":
		_, path, err := filesystem.Resolve(req.Root, req.Root)
		if err != nil {
			return nil, files.ResolveCode(err)
		}
		var exclusions []string
		if h.trace != nil {
			exclusions = files.TreeWatchExclusions(path, filepath.Dir(h.trace.Path()))
		}
		opening, code := files.OpenIndex(ctx, req.Root, exclusions)
		if code != "" {
			return nil, code
		}
		snapshot := opening.Snapshot
		token, pages, code := files.StorePages(snapshot.Records, req.Root, h.identity)
		if code != "" {
			return nil, code
		}
		return struct {
			Generation string   `json:"generation"`
			Cursor     uint64   `json:"cursor"`
			Token      string   `json:"token"`
			Pages      int      `json:"pages"`
			Total      int      `json:"total"`
			Limited    []string `json:"limited"`
			Watching   bool     `json:"watching"`
			Skipped    int      `json:"skipped"`
			Depth      int      `json:"depth"`
			Elapsed    int64    `json:"elapsed"`
		}{snapshot.Generation, snapshot.Cursor, token, pages, len(snapshot.Records), nonNil(snapshot.Limited), opening.Watching,
			snapshot.Skipped, snapshot.Depth, snapshot.Elapsed.Milliseconds()}, ""
	case "files.index.changes":
		if req.Cursor == nil {
			return nil, "invalid_request"
		}
		delta, code := files.IndexChanges(ctx, req.Root, req.Generation, *req.Cursor)
		if code != "" {
			return nil, code
		}
		reply := indexChangesReply{
			Generation: delta.Generation, Cursor: delta.Cursor, Reset: delta.Reset,
			Upserts: delta.Upserts, Removes: delta.Removes, Limited: nonNil(delta.Limited),
		}
		if reply.Upserts == nil {
			reply.Upserts = []filesystem.IndexRecord{}
		}
		if reply.Removes == nil {
			reply.Removes = []string{}
		}
		// Long names can make a delta of few entries too big to send: a fresh snapshot pages instead.
		if encoded, err := json.Marshal(reply); err != nil || len(encoded) > hostapi.PayloadLimit/2 {
			reply = indexChangesReply{Generation: delta.Generation, Cursor: delta.Cursor, Reset: true,
				Upserts: []filesystem.IndexRecord{}, Removes: []string{}, Limited: reply.Limited}
		}
		return reply, ""
	case "files.page":
		value, code := files.Page(req.Token, req.Root, req.Page, h.identity)
		if code != "" {
			return nil, code
		}
		return value, ""
	case "files.watch":
		if req.After == nil {
			return nil, "invalid_request"
		}
		_, path, err := filesystem.Resolve(req.Root, req.Root)
		if err != nil {
			return nil, "invalid_path"
		}
		target := ""
		alias := ""
		if req.Path != "" {
			if req.Path != req.Root && !strings.HasPrefix(req.Path, strings.TrimSuffix(req.Root, "/")+"/") {
				return nil, "invalid_path"
			}
			relative, err := filepath.Rel(req.Root, req.Path)
			if err != nil || strings.HasPrefix(relative, "..") {
				return nil, "invalid_path"
			}
			target = filepath.Join(path, relative)
			_, resolved, err := filesystem.Resolve(req.Root, req.Path)
			if err == nil {
				alias = target
				target = resolved
			} else if !errors.Is(err, os.ErrNotExist) {
				return nil, "invalid_path"
			} else if info, statErr := os.Lstat(req.Path); statErr == nil && info.Mode()&os.ModeSymlink != 0 {
				// Until a broken link resolves, any event under its root can
				// recreate the target. Reads still enforce containment.
				target = ""
			}
		}
		var exclusions []string
		if req.Path == "" && h.trace != nil {
			exclusions = files.TreeWatchExclusions(path, filepath.Dir(h.trace.Path()))
		}
		return files.WaitTarget(ctx, path, target, alias, *req.After, exclusions, req.Path == "")
	}
	return nil, "unsupported_method"
}
