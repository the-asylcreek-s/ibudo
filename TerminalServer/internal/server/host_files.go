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
)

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
		entries, limited, code := filesystem.List(req.Root, req.Path)
		if code != "" {
			return nil, code
		}
		// Preserve the local raw scan bound before client-side natural sorting/capping.
		visible := entries[:0]
		for _, entry := range entries {
			if !req.ShowHidden && strings.HasPrefix(entry.Name, ".") || !req.ShowNoise && filesystem.NoiseName(entry.Name) {
				continue
			}
			visible = append(visible, entry)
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
