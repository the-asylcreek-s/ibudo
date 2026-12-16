// Package toolintegration installs the bundled plugin at stable remote paths.
package toolintegration

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"
)

const maxInput = 4 << 20
const maxContents = 2 << 20
const maxFiles = 512

var unavailable = errors.New("tool integrations unavailable")
var names = []string{"ibudo.nvim"}

// legacy lists plugins earlier versions installed and this one no longer ships.
var legacy = []string{"ibudo-tmux"}

type File struct {
	Path       string `json:"path"`
	Contents   []byte `json:"contents"`
	Executable bool   `json:"executable"`
}
type Plugin struct {
	Name  string `json:"name"`
	Files []File `json:"files"`
}
type Request struct {
	Plugins []Plugin `json:"plugins"`
}

// Install validates the complete request before touching the installation.
// Errors intentionally exclude remote paths and request contents.
func Install(input io.Reader, home string) (result string, err error) {
	return install(input, home, false)
}

func install(input io.Reader, home string, debug bool) (result string, err error) {
	defer func() {
		if err != nil {
			err = unavailable
		}
	}()
	request, err := decode(input)
	if err != nil {
		return "", err
	}
	if !filepath.IsAbs(home) {
		return "", unavailable
	}
	if err = checkDirectory(home); err != nil {
		return "", err
	}
	base := filepath.Join(home, ".ibudo")
	if err = ensureDirectory(base); err != nil {
		return "", err
	}
	base = filepath.Join(base, "integrations")
	if err = ensureDirectory(base); err != nil {
		return "", err
	}
	if debug {
		base = filepath.Join(base, "dev")
		if err = ensureDirectory(base); err != nil {
			return "", err
		}
	}
	lock, err := acquireLock(filepath.Join(base, ".install.lock"), 5*time.Second)
	if err != nil {
		return "", err
	}
	defer lock.Close() // flock is released even when the process exits unexpectedly.
	removeLegacy(base, debug)
	// Inspect all owned trees before recovery or replacement mutates any of them.
	for _, name := range names {
		for _, suffix := range []string{"", ".stage", ".backup"} {
			if err = inspectTree(treePath(base, name, suffix)); err != nil {
				return "", err
			}
		}
	}
	changed := false
	for _, plugin := range request.Plugins {
		destination := treePath(base, plugin.Name, "")
		stage := treePath(base, plugin.Name, ".stage")
		backup := treePath(base, plugin.Name, ".backup")
		if err = recoverSwap(destination, backup); err != nil {
			return "", err
		}
		if err = os.RemoveAll(stage); err != nil {
			return "", err
		}
		matches, matchErr := matchesTree(destination, plugin.Files)
		if matchErr != nil {
			return "", matchErr
		}
		if matches {
			continue
		}
		if err = writeTree(stage, plugin.Files); err != nil {
			return "", err
		}
		verified, verifyErr := matchesTree(stage, plugin.Files)
		if verifyErr != nil || !verified {
			return "", unavailable
		}
		if _, statErr := os.Lstat(destination); statErr == nil {
			if err = os.Rename(destination, backup); err != nil {
				return "", err
			}
		} else if !os.IsNotExist(statErr) {
			return "", statErr
		}
		if err = os.Rename(stage, destination); err != nil {
			// Keep the backup recoverable even if immediate rollback also fails.
			_ = recoverSwap(destination, backup)
			return "", err
		}
		if err = os.RemoveAll(backup); err != nil {
			return "", err
		}
		changed = true
	}
	if changed {
		return "installed", nil
	}
	return "unchanged", nil
}

// removeLegacy deletes what earlier versions installed for the plugins in legacy: the tree, its
// stage and backup, and for a production install the debug copy under dev. It runs with the
// install lock held. A tree that is not ours to remove is left alone, and a failure does not
// stop the install.
func removeLegacy(base string, debug bool) {
	roots := []string{base}
	if !debug {
		roots = append(roots, filepath.Join(base, "dev"))
	}
	for _, root := range roots {
		for _, name := range legacy {
			for _, suffix := range []string{"", ".stage", ".backup"} {
				tree := treePath(root, name, suffix)
				if inspectTree(tree) == nil {
					_ = os.RemoveAll(tree)
				}
			}
		}
	}
}

func decode(input io.Reader) (Request, error) {
	var request Request
	data, err := io.ReadAll(io.LimitReader(input, maxInput+1))
	if err != nil || len(data) > maxInput {
		return request, unavailable
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&request); err != nil {
		return request, unavailable
	}
	if decoder.Decode(new(any)) != io.EOF || len(request.Plugins) != len(names) {
		return request, unavailable
	}
	seen := map[string]bool{}
	count, size := 0, 0
	for _, plugin := range request.Plugins {
		if !slices.Contains(names, plugin.Name) || seen[plugin.Name] || len(plugin.Files) == 0 {
			return request, unavailable
		}
		seen[plugin.Name] = true
		paths := map[string]bool{}
		for _, file := range plugin.Files {
			count++
			size += len(file.Contents)
			if count > maxFiles || size > maxContents || file.Path == "." || file.Path == "" || path.Clean(file.Path) != file.Path || strings.HasPrefix(file.Path, "/") || strings.HasPrefix(file.Path, "../") || strings.ContainsAny(file.Path, "\\\x00") || file.Path == ".." || len(file.Path) > 1024 || paths[file.Path] {
				return request, unavailable
			}
			paths[file.Path] = true
		}
		for name := range paths {
			for parent := path.Dir(name); parent != "."; parent = path.Dir(parent) {
				if paths[parent] {
					return request, unavailable
				}
			}
		}
	}
	return request, nil
}

func treePath(base, name, suffix string) string {
	if suffix != "" {
		name = "." + name + suffix
	}
	return filepath.Join(base, name)
}

func owned(info os.FileInfo) bool {
	stat, ok := info.Sys().(*syscall.Stat_t)
	return ok && stat.Uid == uint32(os.Geteuid()) && info.Mode().Perm()&0022 == 0 && (info.IsDir() || stat.Nlink == 1)
}
func checkDirectory(name string) error {
	info, err := os.Lstat(name)
	if err != nil {
		return err
	}
	if !info.IsDir() || !owned(info) {
		return unavailable
	}
	return nil
}
func ensureDirectory(name string) error {
	if err := os.Mkdir(name, 0700); err != nil && !os.IsExist(err) {
		return err
	}
	return checkDirectory(name)
}
func inspectTree(name string) error {
	if _, err := os.Lstat(name); os.IsNotExist(err) {
		return nil
	}
	count := 0
	return filepath.Walk(name, func(current string, info os.FileInfo, err error) error {
		if err != nil {
			return err
		}
		count++
		if count > 4096 || !owned(info) || (!info.IsDir() && !info.Mode().IsRegular()) || (current == name && !info.IsDir()) {
			return unavailable
		}
		return nil
	})
}
func acquireLock(name string, timeout time.Duration) (*os.File, error) {
	lock, err := os.OpenFile(name, os.O_CREATE|os.O_RDWR|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0600)
	if err != nil {
		return nil, err
	}
	info, err := lock.Stat()
	if err != nil || !info.Mode().IsRegular() || !owned(info) {
		lock.Close()
		return nil, unavailable
	}
	deadline := time.Now().Add(timeout)
	for {
		err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return lock, nil
		}
		if (err != syscall.EWOULDBLOCK && err != syscall.EAGAIN) || !time.Now().Before(deadline) {
			lock.Close()
			return nil, unavailable
		}
		time.Sleep(20 * time.Millisecond)
	}
}
func recoverSwap(destination, backup string) error {
	if _, err := os.Lstat(backup); os.IsNotExist(err) {
		return nil
	} else if err != nil {
		return err
	}
	if _, err := os.Lstat(destination); os.IsNotExist(err) {
		return os.Rename(backup, destination)
	} else if err != nil {
		return err
	}
	return os.RemoveAll(backup)
}
func writeTree(stage string, files []File) error {
	if err := os.Mkdir(stage, 0700); err != nil {
		return err
	}
	for _, file := range files {
		name := filepath.Join(stage, filepath.FromSlash(file.Path))
		if err := os.MkdirAll(filepath.Dir(name), 0700); err != nil {
			return err
		}
		mode := os.FileMode(0600)
		if file.Executable {
			mode = 0700
		}
		if err := os.WriteFile(name, file.Contents, mode); err != nil {
			return err
		}
	}
	return nil
}
func matchesTree(destination string, files []File) (bool, error) {
	if _, err := os.Lstat(destination); os.IsNotExist(err) {
		return false, nil
	} else if err != nil {
		return false, err
	}
	expected := map[string]File{}
	directories := map[string]bool{".": true}
	for _, file := range files {
		expected[file.Path] = file
		for parent := path.Dir(file.Path); parent != "."; parent = path.Dir(parent) {
			directories[parent] = true
		}
	}
	matches, count := true, 0
	err := filepath.Walk(destination, func(name string, info os.FileInfo, err error) error {
		if err != nil {
			return err
		}
		relative, err := filepath.Rel(destination, name)
		if err != nil {
			return err
		}
		if info.IsDir() {
			if !directories[relative] {
				matches = false
			}
			return nil
		}
		file, ok := expected[relative]
		if !ok || info.Size() != int64(len(file.Contents)) || (info.Mode().Perm()&0111 != 0) != file.Executable {
			matches = false
			return nil
		}
		data, err := os.ReadFile(name)
		if err != nil {
			return err
		}
		if !bytes.Equal(data, file.Contents) {
			matches = false
		}
		count++
		return nil
	})
	return matches && count == len(files), err
}
