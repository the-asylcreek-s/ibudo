package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"ibudo-remote/filesystem"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

var fileSearchPages = struct {
	sync.Mutex
	next   uint64
	values map[string]fileSearchPageSet
}{values: map[string]fileSearchPageSet{}}

type fileSearchPageSet struct {
	data    []json.RawMessage
	expires time.Time
	owner   hostapi.Identity
	root    string
	bytes   int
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
			return nil, resolveCode(err)
		}
		info, err := os.Stat(resolved)
		if err != nil {
			return nil, resolveCode(err)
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
		token, pages, code := storeFilePages(visible[min(512, len(visible)):], req.Root, h.identity)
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
		token, pages, code := storeFilePages(scan.Records, req.Root, h.identity)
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
		fileSearchPages.Lock()
		defer fileSearchPages.Unlock()
		pages, ok := fileSearchPages.values[req.Token]
		if !ok || pages.owner != h.identity || pages.root != req.Root || time.Now().After(pages.expires) || req.Page < 0 || req.Page >= len(pages.data) {
			return nil, "stale_cursor"
		}
		value := pages.data[req.Page]
		if req.Page == len(pages.data)-1 {
			delete(fileSearchPages.values, req.Token)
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
			exclusions = fileTreeWatchExclusions(path, filepath.Dir(h.trace.Path()))
		}
		return waitHostFilesTarget(ctx, path, target, alias, *req.After, exclusions, req.Path == "")
	}
	return nil, "unsupported_method"
}

func resolveCode(err error) string {
	switch {
	case errors.Is(err, os.ErrNotExist):
		return "not_found"
	case errors.Is(err, os.ErrPermission):
		return "permission_denied"
	case errors.Is(err, syscall.ENOTDIR):
		return "not_directory"
	}
	return "invalid_path"
}

// Files watches feed back into the indexer. An ancestor watch must ignore
// Ibudo's own state, including index writes and the traces produced by refreshes.
func fileTreeWatchExclusions(root, stateDir string) []string {
	dirs := []string{stateDir}
	appDir := filepath.Dir(stateDir)
	supportDir := filepath.Dir(appDir)
	libraryDir := filepath.Dir(supportDir)
	if filepath.Base(stateDir) == "server" && filepath.Base(supportDir) == "Application Support" && filepath.Base(libraryDir) == "Library" {
		// The state directory stays listed for a watch rooted at the app directory itself.
		dirs = append(dirs, appDir, filepath.Join(libraryDir, "Logs", filepath.Base(appDir)))
	}
	watched, err := os.Stat(root)
	if err != nil {
		return nil
	}
	var excluded []string
	for _, dir := range dirs {
		resolved, err := filepath.EvalSymlinks(dir)
		if err != nil {
			continue
		}
		// Compared by identity: on a case-insensitive volume the root can be spelled differently.
		for parent := filepath.Dir(resolved); ; parent = filepath.Dir(parent) {
			if info, err := os.Stat(parent); err == nil && os.SameFile(info, watched) {
				excluded = append(excluded, resolved)
				break
			}
			if parent == filepath.Dir(parent) {
				break
			}
		}
	}
	return excluded
}

// Snapshots bound transport pages without rescanning a changing directory. They
// expire on abandonment and are released after the last page.
func storeFilePages[T any](values []T, root string, owner hostapi.Identity) (string, int, string) {
	if len(values) == 0 {
		return "", 0, ""
	}
	pages := []json.RawMessage{}
	bytes := 0
	for start := 0; start < len(values); start += 256 {
		data, err := json.Marshal(values[start:min(start+256, len(values))])
		if err != nil || len(data) > hostapi.PayloadLimit {
			return "", 0, "too_large"
		}
		bytes += len(data)
		if bytes > 32*1024*1024 {
			return "", 0, "too_large"
		}
		pages = append(pages, data)
	}
	fileSearchPages.Lock()
	defer fileSearchPages.Unlock()
	for key, value := range fileSearchPages.values {
		if time.Now().After(value.expires) {
			delete(fileSearchPages.values, key)
		}
	}
	totalBytes := bytes
	for _, value := range fileSearchPages.values {
		totalBytes += value.bytes
	}
	if len(fileSearchPages.values) >= 8 || totalBytes > 32*1024*1024 {
		return "", 0, "busy"
	}
	fileSearchPages.next++
	token := fmt.Sprint(fileSearchPages.next)
	fileSearchPages.values[token] = fileSearchPageSet{data: pages, expires: time.Now().Add(time.Minute), owner: owner, root: root, bytes: bytes}
	// A cancelled listing may never make another request to trigger cleanup.
	// Capture only the monotonically assigned token, never the page buffers.
	time.AfterFunc(time.Minute, func() {
		fileSearchPages.Lock()
		delete(fileSearchPages.values, token)
		fileSearchPages.Unlock()
	})
	return token, len(pages), ""
}
