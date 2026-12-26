package remotefs

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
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

// LocalList lists one directory. Noise names, and hidden ones the caller does not want, are dropped by
// name, before the per-entry lstat that a large directory would otherwise pay for each of them. The
// second result names children whose path no request could carry.
func LocalList(rootPath, path string, showHidden bool, noise []string) ([]LocalEntry, []string, bool, string) {
	canonicalRoot, canonicalPath, err := LocalPath(rootPath, path)
	if err != nil {
		return nil, nil, false, errorCode(err)
	}
	root, err := os.OpenRoot(canonicalRoot)
	if err != nil {
		return nil, nil, false, errorCode(err)
	}
	defer root.Close()
	relative, _ := filepath.Rel(canonicalRoot, canonicalPath)
	file, err := openLocalDirectory(root, relative)
	if err != nil {
		return nil, nil, false, errorCode(err)
	}
	defer file.Close()
	children, err := file.ReadDir(32001) // Existing local raw scan budget: 2,000 rows x 16 + 1.
	if err != nil && err != io.EOF {
		return nil, nil, false, errorCode(err)
	}
	entries := make([]LocalEntry, 0, len(children))
	var omitted []string
	for _, child := range children {
		name := child.Name()
		if !showHidden && strings.HasPrefix(name, ".") || slices.Contains(noise, name) {
			continue
		}
		if !validPath(filepath.Join(path, name)) {
			omitted = append(omitted, name)
			continue
		}
		info, err := child.Info()
		if err != nil {
			continue
		}
		entries = append(entries, LocalEntry{Entry: Entry{Name: child.Name(), Metadata: metadata(info)}, Modified: float64(info.ModTime().UnixNano()) / 1e9})
	}
	return entries, omitted, len(children) == 32001, ""
}

// searchRecord is what a search keeps of one entry; Path is absolute.
type searchRecord struct {
	Path     string
	Kind     string
	Size     int64
	Modified float64
}

// searchEntry is the record a search keeps for one directory entry, or false when it leaves the
// entry out: ignored, unreadable, an invalid path, or a symlink that leaves base. relative is the
// entry's path below base. Ignored names are dropped on the directory entry alone, before the
// per-entry lstat. The incremental index uses it, and so does the reference walk in the tests.
func searchEntry(base, relative string, isDir bool, stat func() (os.FileInfo, error), ignore *ignoreStack) (searchRecord, bool) {
	if ignore.isIgnored(filepath.Base(relative), isDir) {
		return searchRecord{}, false
	}
	info, err := stat()
	if err != nil {
		return searchRecord{}, false
	}
	absolute := filepath.Join(base, relative)
	if !validPath(absolute) {
		return searchRecord{}, false
	}
	if info.Mode()&os.ModeSymlink != 0 {
		if _, _, err := LocalPath(base, absolute); err != nil {
			return searchRecord{}, false
		}
	}
	return searchRecord{absolute, metadata(info).Kind, info.Size(), float64(info.ModTime().UnixNano()) / 1e9}, true
}

// NoiseKey is the same for two lists of the same names, whatever their order and repeats. Indexes and
// watchers of one folder are shared by it.
func NoiseKey(noise []string) string {
	names := slices.Clone(noise)
	slices.Sort(names)
	return fmt.Sprintf("%q", slices.Compact(names))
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
