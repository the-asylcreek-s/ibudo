package remotefs

import (
	"context"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

// Local operations follow contained symlinks, unlike the managed SSH protocol.
// All actual reads still use os.Root after canonicalization.
func LocalRead(payload []byte) ([]byte, string) {
	var req request
	if !decodeRequest(payload, &req) {
		return nil, "invalid_path"
	}
	root, name, err := LocalPath(req.Root, req.Path)
	if err != nil {
		return nil, errorCode(err)
	}
	var fields map[string]json.RawMessage
	_ = json.Unmarshal(payload, &fields)
	fields["root"], _ = json.Marshal(root)
	fields["path"], _ = json.Marshal(name)
	encoded, _ := json.Marshal(fields)
	return execute(context.Background(), encoded, true)
}

func LocalPath(root, name string) (string, string, error) {
	if !validPath(root) || !validPath(name) || !contained(name, root) {
		return "", "", errInvalidPath
	}
	resolvedRoot, err := filepath.EvalSymlinks(root)
	if err != nil {
		return "", "", err
	}
	resolved, err := filepath.EvalSymlinks(name)
	if err != nil {
		return "", "", err
	}
	if !contained(resolved, resolvedRoot) {
		return "", "", errInvalidPath
	}
	return resolvedRoot, resolved, nil
}
func contained(name, root string) bool {
	return root == "/" || name == root || strings.HasPrefix(name, root+"/")
}

type LocalEntry struct {
	Entry
	Modified float64 `json:"modified"`
}

// LocalList lists one directory. Hidden and noise names the caller does not want are dropped by
// name, before the per-entry lstat that a large directory would otherwise pay for each of them.
func LocalList(rootPath, path string, showHidden, showNoise bool) ([]LocalEntry, bool, string) {
	canonicalRoot, canonicalPath, err := LocalPath(rootPath, path)
	if err != nil {
		return nil, false, errorCode(err)
	}
	root, err := os.OpenRoot(canonicalRoot)
	if err != nil {
		return nil, false, errorCode(err)
	}
	defer root.Close()
	relative, _ := filepath.Rel(canonicalRoot, canonicalPath)
	file, err := openLocalDirectory(root, relative)
	if err != nil {
		return nil, false, errorCode(err)
	}
	defer file.Close()
	children, err := file.ReadDir(32001) // Existing local raw scan budget: 2,000 rows x 16 + 1.
	if err != nil && err != io.EOF {
		return nil, false, errorCode(err)
	}
	entries := make([]LocalEntry, 0, len(children))
	for _, child := range children {
		name := child.Name()
		if !showHidden && strings.HasPrefix(name, ".") || !showNoise && LocalNoiseName(name) {
			continue
		}
		if !validPath(filepath.Join(path, name)) {
			continue
		}
		info, err := child.Info()
		if err != nil {
			continue
		}
		entries = append(entries, LocalEntry{Entry: Entry{Name: child.Name(), Metadata: metadata(info)}, Modified: float64(info.ModTime().UnixNano()) / 1e9})
	}
	return entries, len(children) == 32001, ""
}

type LocalSearchRecord struct {
	Path     string  `json:"path"`
	Kind     string  `json:"kind"`
	Size     int64   `json:"size"`
	Modified float64 `json:"modified"`
}
type LocalSearchResult struct {
	Records []LocalSearchRecord `json:"records"`
	Skipped int                 `json:"skipped"`
	Limited int                 `json:"limited"`
	Depth   int                 `json:"depth"`
	Elapsed int64               `json:"elapsed"`
	Reasons []string            `json:"reasons"`
}

// LocalSearch walks the root once. The server no longer serves it; the incremental Index is tested
// against it as the reference for what a fresh scan finds.
func LocalSearch(ctx context.Context, path string, count, depth, milliseconds int) (LocalSearchResult, string) {
	return localSearch(ctx, path, count, depth, milliseconds, globalIgnoreSet())
}

// localSearch is LocalSearch with the global excludes given, so a test need not set the environment.
func localSearch(ctx context.Context, path string, count, depth, milliseconds int, global *ignoreSet) (LocalSearchResult, string) {
	result := LocalSearchResult{Records: []LocalSearchRecord{}, Reasons: []string{}}
	canonical, _, err := LocalPath(path, path)
	if err != nil {
		return result, errorCode(err)
	}
	root, err := os.OpenRoot(canonical)
	if err != nil {
		return result, errorCode(err)
	}
	defer root.Close()
	started := time.Now()
	reasons := map[string]bool{}
	stopped := false
	// Breadth-first: a limited index covers every top-level folder before any folder goes deep.
	type queued struct {
		name   string
		level  int
		ignore *ignoreStack
	}
	queue := []queued{{".", 0, containingIgnoreStack(canonical, global)}}
	scan := func(entry queued) error {
		name, level, ignore := entry.name, entry.level, entry.ignore
		f, err := openLocalDirectory(root, name)
		if err != nil {
			return err
		}
		defer f.Close()
		directory := filepath.Join(canonical, name)
		if level > 0 && pathExists(filepath.Join(directory, ".git")) {
			ignore = repositoryIgnoreStack(directory, global)
		}
		ignore = ignore.withGitignore(directory)
		for {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			if time.Since(started).Milliseconds() > int64(milliseconds) {
				reasons["elapsedTime"] = true
				stopped = true
				return nil
			}
			children, err := f.ReadDir(64)
			if err != nil && err != io.EOF {
				return err
			}
			for _, child := range children {
				if ctx.Err() != nil {
					return ctx.Err()
				}
				if time.Since(started).Milliseconds() > int64(milliseconds) {
					reasons["elapsedTime"] = true
					stopped = true
					return nil
				}
				if strings.HasPrefix(child.Name(), ".") || LocalNoiseName(child.Name()) {
					result.Skipped++
					continue
				}
				if level+1 > depth {
					reasons["depth"] = true
					result.Skipped++
					continue
				}
				if len(result.Records) >= count {
					reasons["recordCount"] = true
					stopped = true
					return nil
				}
				relative := filepath.Join(name, child.Name())
				record, ok := searchEntry(path, relative, child.IsDir(), child.Info, ignore)
				if !ok {
					result.Skipped++
					continue
				}
				result.Records = append(result.Records, record)
				result.Depth = max(result.Depth, level+1)
				if record.Kind == "directory" {
					queue = append(queue, queued{relative, level + 1, ignore.entering(child.Name())})
				}
			}
			if err == io.EOF {
				return nil
			}
		}
	}
	for i := 0; i < len(queue) && !stopped; i++ {
		if err := scan(queue[i]); err != nil {
			if i == 0 || ctx.Err() != nil {
				return result, errorCode(err)
			}
			result.Skipped++
		}
	}
	result.Elapsed = time.Since(started).Milliseconds()
	for _, reason := range []string{"depth", "recordCount", "elapsedTime"} {
		if reasons[reason] {
			result.Reasons = append(result.Reasons, reason)
			result.Limited++
		}
	}
	return result, ""
}

// searchEntry is the record a search keeps for one directory entry, or false when it leaves the
// entry out: ignored, unreadable, an invalid path, or a symlink that leaves base. relative is the
// entry's path below base. Ignored names are dropped on the directory entry alone, before the
// per-entry lstat. The LocalSearch walk and the incremental index share it.
func searchEntry(base, relative string, isDir bool, stat func() (os.FileInfo, error), ignore *ignoreStack) (LocalSearchRecord, bool) {
	if ignore.isIgnored(filepath.Base(relative), isDir) {
		return LocalSearchRecord{}, false
	}
	info, err := stat()
	if err != nil {
		return LocalSearchRecord{}, false
	}
	absolute := filepath.Join(base, relative)
	if !validPath(absolute) {
		return LocalSearchRecord{}, false
	}
	if info.Mode()&os.ModeSymlink != 0 {
		if _, _, err := LocalPath(base, absolute); err != nil {
			return LocalSearchRecord{}, false
		}
	}
	return LocalSearchRecord{absolute, metadata(info).Kind, info.Size(), float64(info.ModTime().UnixNano()) / 1e9}, true
}

func LocalNoiseName(name string) bool {
	switch name {
	case ".DS_Store", ".build", ".cache", ".git", ".next", ".svelte-kit", ".swiftpm", "build", "dist", "node_modules", "target", "vendor":
		return true
	}
	return false
}

// Directory names may be replaced between enumeration and open. Nonblocking
// opens keep a FIFO replacement from escaping the scan's deadline.
func openLocalDirectory(root *os.Root, name string) (*os.File, error) {
	file, err := root.OpenFile(name, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, err
	}
	info, err := file.Stat()
	if err != nil {
		file.Close()
		return nil, err
	}
	if !info.IsDir() {
		file.Close()
		return nil, syscall.ENOTDIR
	}
	return file, nil
}
