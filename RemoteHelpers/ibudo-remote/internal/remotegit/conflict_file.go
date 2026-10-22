package remotegit

import (
	"bytes"
	"crypto/rand"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"unicode/utf8"
)

const conflictByteLimit = 4 * 1024 * 1024
const ConflictInputLimit = 16 * 1024 * 1024

type conflictFile struct {
	parent            *os.Root
	file              *os.File
	name              string
	identity          []byte
	data              []byte
	info              *syscall.Stat_t
	installedIdentity []byte
	directoryIdentity string
	attrs             map[string][]byte
}

func timeSignature(a, b syscall.Timespec) string {
	return fmt.Sprintf("%d:%d:%d:%d", a.Sec, a.Nsec, b.Sec, b.Nsec)
}
func fileSignature(s *syscall.Stat_t) string {
	return fmt.Sprintf("%d:%d:%d:%d:%d:%d:%d:%s", s.Dev, s.Ino, s.Mode, s.Uid, s.Gid, s.Nlink, s.Size, conflictTimes(s))
}

// Pin each directory while refusing symlinks, including aliases inside the repository.
func conflictDirectory(path string) (*os.Root, string, error) {
	if !filepath.IsAbs(path) || filepath.Clean(path) != path {
		return nil, "", conflictError("unsupported")
	}
	current, err := os.OpenRoot("/")
	if err != nil {
		return nil, "", err
	}
	identity := ""
	for _, component := range strings.Split(strings.TrimPrefix(path, "/"), "/") {
		if component == "" {
			continue
		}
		before, e := current.Lstat(component)
		if e != nil || !before.IsDir() || before.Mode()&os.ModeSymlink != 0 {
			current.Close()
			return nil, "", conflictError("unsupported")
		}
		next, e := current.OpenRoot(component)
		if e != nil {
			current.Close()
			return nil, "", e
		}
		after, e := next.Stat(".")
		current.Close()
		if e != nil || !os.SameFile(before, after) {
			next.Close()
			return nil, "", conflictError("stale")
		}
		stat := after.Sys().(*syscall.Stat_t)
		identity += fmt.Sprintf("/%d:%d", stat.Dev, stat.Ino)
		current = next
	}
	return current, identity, nil
}

func openConflictFile(root, path string) (*conflictFile, error) {
	if path == "" || path == "." || filepath.IsAbs(path) || filepath.Clean(path) != path || path == ".." || strings.HasPrefix(path, "../") || strings.ContainsRune(path, 0) {
		return nil, conflictError("unsupported")
	}
	parent, chain, err := conflictDirectory(filepath.Dir(filepath.Join(root, path)))
	if err != nil {
		return nil, err
	}
	before, err := parent.Lstat(filepath.Base(path))
	if err != nil || !before.Mode().IsRegular() {
		parent.Close()
		return nil, conflictError("unsupported")
	}
	file, err := parent.OpenFile(filepath.Base(path), os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		parent.Close()
		return nil, conflictError("unsupported")
	}
	value := &conflictFile{parent: parent, file: file, name: filepath.Base(path), directoryIdentity: chain}
	info, err := file.Stat()
	if err != nil {
		value.close()
		return nil, err
	}
	stat := info.Sys().(*syscall.Stat_t)
	if !os.SameFile(before, info) {
		value.close()
		return nil, conflictError("stale")
	}
	if !info.Mode().IsRegular() || stat.Nlink != 1 || stat.Uid != uint32(os.Getuid()) || stat.Mode&0222 == 0 || stat.Mode&07000 != 0 || stat.Size > conflictByteLimit || !conflictMetadataSupported(file, stat) {
		value.close()
		return nil, conflictError("unsupported")
	}
	attrs, err := conflictXattrs(file)
	if err != nil {
		value.close()
		return nil, err
	}
	value.attrs = attrs
	data, err := io.ReadAll(io.LimitReader(file, conflictByteLimit+1))
	if err != nil || len(data) > conflictByteLimit || !utf8.Valid(data) || bytes.IndexByte(data, 0) >= 0 {
		value.close()
		return nil, conflictError("unsupported")
	}
	value.info = stat
	value.data = data
	value.identity = append([]byte(chain+":"+fileSignature(stat)), encodedConflictXattrs(attrs)...)
	if err := value.validate(); err != nil {
		value.close()
		return nil, err
	}
	return value, nil
}
func (f *conflictFile) close() { f.file.Close(); f.parent.Close() }
func (f *conflictFile) validate() error {
	attrs, err := conflictXattrs(f.file)
	if err != nil || !bytes.Equal(encodedConflictXattrs(attrs), encodedConflictXattrs(f.attrs)) {
		return conflictError("stale")
	}
	info, err := f.parent.Lstat(f.name)
	if err != nil || fileSignature(info.Sys().(*syscall.Stat_t)) != fileSignature(f.info) {
		return conflictError("stale")
	}
	data, err := io.ReadAll(io.NewSectionReader(f.file, 0, conflictByteLimit+1))
	if err != nil || !bytes.Equal(data, f.data) {
		return conflictError("stale")
	}
	return nil
}
func privateConflictWrite(root *os.Root, name string, data []byte) error {
	f, err := root.OpenFile(name, os.O_WRONLY|os.O_CREATE|os.O_EXCL|syscall.O_NOFOLLOW, 0600)
	if err != nil {
		return err
	}
	defer f.Close()
	if _, err = f.Write(data); err != nil {
		return err
	}
	return f.Sync()
}
func syncConflictDirectory(root *os.Root) error {
	f, err := root.Open(".")
	if err != nil {
		return err
	}
	defer f.Close()
	return f.Sync()
}
func (f *conflictFile) replace(data []byte, gitDir, path string, validate func() error) error {
	if len(data) > conflictByteLimit || !utf8.Valid(data) || bytes.IndexByte(data, 0) >= 0 {
		return conflictError("unsupported")
	}
	recoveryRoot, _, err := conflictDirectory(gitDir)
	if err != nil {
		return err
	}
	defer recoveryRoot.Close()
	if err = recoveryRoot.Mkdir("ibudo-conflict-recovery", 0700); err != nil && !os.IsExist(err) {
		return err
	}
	if err = syncConflictDirectory(recoveryRoot); err != nil {
		return err
	}
	recovery, _, err := conflictDirectory(filepath.Join(gitDir, "ibudo-conflict-recovery"))
	if err != nil {
		return err
	}
	defer recovery.Close()
	info, err := recovery.Stat(".")
	if err != nil || info.Mode().Perm() != 0700 || info.Sys().(*syscall.Stat_t).Uid != uint32(os.Getuid()) {
		return conflictError("unsupported")
	}
	var id [16]byte
	if _, err = rand.Read(id[:]); err != nil {
		return err
	}
	id[6] = (id[6] & 15) | 64
	id[8] = (id[8] & 63) | 128
	name := fmt.Sprintf("%x-%x-%x-%x-%x", id[:4], id[4:6], id[6:8], id[8:10], id[10:])
	temporary := ".ibudo-conflict-" + name
	defer f.parent.Remove(temporary)
	target, err := f.parent.OpenFile(temporary, os.O_WRONLY|os.O_CREATE|os.O_EXCL|syscall.O_NOFOLLOW, 0600)
	if err != nil {
		return err
	}
	defer target.Close()
	if _, err = target.Write(data); err != nil {
		return err
	}
	if err = target.Chown(int(f.info.Uid), int(f.info.Gid)); err != nil {
		return err
	}
	if err = target.Chmod(os.FileMode(f.info.Mode & 0777)); err != nil {
		return err
	}
	for key, value := range f.attrs {
		if _, err = conflictXattrCall(target, "set", key, value); err != nil {
			return err
		}
	}
	targetInfo, err := target.Stat()
	if err != nil || !conflictMetadataSupported(target, targetInfo.Sys().(*syscall.Stat_t)) {
		return conflictError("unsupported")
	}
	copied, err := conflictXattrs(target)
	if err != nil || !bytes.Equal(encodedConflictXattrs(copied), encodedConflictXattrs(f.attrs)) {
		return conflictError("unsupported")
	}
	if err = target.Sync(); err != nil {
		return err
	}
	if err = privateConflictWrite(recovery, name, f.data); err != nil {
		return err
	}
	if err = privateConflictWrite(recovery, name+".path", []byte(path)); err != nil {
		return err
	}
	if err = syncConflictDirectory(recovery); err != nil {
		return err
	}
	if err = validate(); err != nil {
		return err
	}
	if err = f.validate(); err != nil {
		return err
	}
	// Check-before-rename intentionally does not promise CAS against external editors.
	if err = f.parent.Rename(temporary, f.name); err != nil {
		return err
	}
	// Rename changes ctime. Capture the installed metadata from the pinned FD
	// before recapture can observe an external editor's later save.
	installed, err := target.Stat()
	if err != nil {
		return conflictError("uncertain")
	}
	installedAttrs, err := conflictXattrs(target)
	if err != nil || !bytes.Equal(encodedConflictXattrs(installedAttrs), encodedConflictXattrs(f.attrs)) {
		return conflictError("uncertain")
	}
	after, err := target.Stat()
	if err != nil || fileSignature(installed.Sys().(*syscall.Stat_t)) != fileSignature(after.Sys().(*syscall.Stat_t)) {
		return conflictError("uncertain")
	}
	f.installedIdentity = append([]byte(f.directoryIdentity+":"+fileSignature(installed.Sys().(*syscall.Stat_t))), encodedConflictXattrs(installedAttrs)...)
	if err = syncConflictDirectory(f.parent); err != nil {
		return conflictError("uncertain")
	}
	return nil
}
