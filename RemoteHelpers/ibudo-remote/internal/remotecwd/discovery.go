package remotecwd

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"time"
)

var locatorPattern = regexp.MustCompile(`^[0-9a-f]{32}$`)
var currentEffectiveUID = func() uint32 { return uint32(os.Geteuid()) }
var fileOwnerUID = func(info os.FileInfo) (uint32, bool) {
	stat, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		return 0, false
	}
	return stat.Uid, true
}
var openNamespaceLock = os.OpenFile
var lstatNode = os.Lstat
var readPublication = os.ReadFile
var renamePublication = os.Rename
var removePublication = os.Remove
var flockNamespace = syscall.Flock
var closeNamespaceLock = func(file *os.File) error { return file.Close() }

const (
	namespaceLockName          = ".publication.lock"
	publicationLockTimeout     = 500 * time.Millisecond
	publicationLockRetryPeriod = 5 * time.Millisecond
)

type Publication struct {
	path       string
	socketPath string
	content    string
}

func DefaultNamespace(home string) string {
	return filepath.Join(home, ".ibudo", "remote-cwd-v1")
}

func Publish(root, locator, socketPath string) (*Publication, error) {
	if !locatorPattern.MatchString(locator) || !filepath.IsAbs(root) || !filepath.IsAbs(socketPath) {
		return nil, errors.New("invalid cwd publication")
	}
	if err := ensureOwnerDirectory(root); err != nil {
		return nil, err
	}
	if err := verifySocket(socketPath); err != nil {
		return nil, err
	}
	token := make([]byte, 16)
	if _, err := rand.Read(token); err != nil {
		return nil, err
	}
	content := "v1\n" + socketPath + "\n" + hex.EncodeToString(token) + "\n"
	path := filepath.Join(root, locator)
	var publication *Publication
	err := withPublicationNamespaceLock(root, func() error {
		temporary, err := os.CreateTemp(root, ".publication-*")
		if err != nil {
			return err
		}
		temporaryPath := temporary.Name()
		removeTemporary := func() error { return removePublication(temporaryPath) }
		if err := temporary.Chmod(0600); err != nil {
			return errors.Join(err, temporary.Close(), removeTemporary())
		}
		if _, err := temporary.WriteString(content); err != nil {
			return errors.Join(err, temporary.Close(), removeTemporary())
		}
		if err := temporary.Sync(); err != nil {
			return errors.Join(err, temporary.Close(), removeTemporary())
		}
		if err := temporary.Close(); err != nil {
			return errors.Join(err, removeTemporary())
		}
		if err := renamePublication(temporaryPath, path); err != nil {
			return errors.Join(err, removeTemporary())
		}
		publication = &Publication{path: path, socketPath: socketPath, content: content}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return publication, nil
}

func Resolve(root, locator string) (string, error) {
	if !locatorPattern.MatchString(locator) || !filepath.IsAbs(root) {
		return "", errors.New("invalid cwd locator")
	}
	if err := verifyOwnerNode(root, true, 0700); err != nil {
		return "", err
	}
	path := filepath.Join(root, locator)
	if err := verifyOwnerNode(path, false, 0600); err != nil {
		return "", err
	}
	file, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NONBLOCK|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return "", errors.New("invalid cwd publication")
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm() != 0600 || verifyOwner(info) != nil {
		return "", errors.New("invalid cwd publication")
	}
	data, err := io.ReadAll(io.LimitReader(file, 4161))
	if err != nil || len(data) == 0 || len(data) > 4160 || data[len(data)-1] != '\n' {
		return "", errors.New("invalid cwd publication")
	}
	fields := strings.Split(string(data), "\n")
	if len(fields) != 4 || fields[0] != "v1" || !locatorPattern.MatchString(fields[2]) || fields[3] != "" {
		return "", errors.New("invalid cwd publication")
	}
	socketPath := fields[1]
	if !filepath.IsAbs(socketPath) || strings.ContainsAny(socketPath, "\x00\n\r") {
		return "", errors.New("invalid cwd publication")
	}
	if err := verifySocket(socketPath); err != nil {
		return "", errors.Join(err, removePublicationIfMatches(path, string(data)))
	}
	return socketPath, nil
}

func removePublicationIfMatches(path, content string) error {
	return withCleanupNamespaceLock(filepath.Dir(path), func() error {
		if err := verifyOwnerNode(path, false, 0600); err != nil {
			if os.IsNotExist(err) {
				return nil
			}
			return err
		}
		data, err := readPublication(path)
		if err != nil {
			return err
		}
		if string(data) != content {
			return nil
		}
		return removePublication(path)
	})
}

func (publication *Publication) Close() error {
	return removePublicationIfMatches(publication.path, publication.content)
}

func withPublicationNamespaceLock(root string, action func() error) error {
	return withNamespaceLock(root, acquirePublicationLock, action)
}

func withCleanupNamespaceLock(root string, action func() error) error {
	return withNamespaceLock(root, acquireCleanupLock, action)
}

func withNamespaceLock(root string, acquire func(int) error, action func() error) error {
	lock, err := openFixedNamespaceLock(root)
	if err != nil {
		return err
	}
	descriptor := int(lock.Fd())
	syscall.CloseOnExec(descriptor)
	if err := acquire(descriptor); err != nil {
		return errors.Join(err, closeNamespaceLock(lock))
	}
	actionErr := action()
	unlockErr := flockNamespace(descriptor, syscall.LOCK_UN)
	closeErr := closeNamespaceLock(lock)
	return errors.Join(actionErr, unlockErr, closeErr)
}

func acquireCleanupLock(descriptor int) error {
	if err := flockNamespace(descriptor, syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		return errors.Join(errors.New("cwd namespace busy"), err)
	}
	return nil
}

func acquirePublicationLock(descriptor int) error {
	deadline := time.Now().Add(publicationLockTimeout)
	for {
		err := flockNamespace(descriptor, syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return nil
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) && !errors.Is(err, syscall.EAGAIN) {
			return err
		}
		remaining := time.Until(deadline)
		if remaining <= 0 {
			return errors.Join(errors.New("cwd namespace busy"), err)
		}
		delay := min(publicationLockRetryPeriod, remaining)
		time.Sleep(delay)
	}
}

func openFixedNamespaceLock(root string) (*os.File, error) {
	path := filepath.Join(root, namespaceLockName)
	lock, err := openNamespaceLock(path, os.O_RDWR|os.O_CREATE|os.O_EXCL, 0600)
	if err == nil {
		if err := lock.Chmod(0600); err != nil {
			return nil, errors.Join(err, closeNamespaceLock(lock))
		}
	} else if os.IsExist(err) {
		lock, err = openNamespaceLock(path, os.O_RDWR, 0)
	}
	if err != nil {
		return nil, err
	}
	pathInfo, err := lstatNode(path)
	if err != nil {
		return nil, errors.Join(err, closeNamespaceLock(lock))
	}
	fileInfo, err := lock.Stat()
	if err != nil {
		return nil, errors.Join(err, closeNamespaceLock(lock))
	}
	if pathInfo.Mode()&os.ModeSymlink != 0 || !pathInfo.Mode().IsRegular() || pathInfo.Mode().Perm() != 0600 || !os.SameFile(pathInfo, fileInfo) {
		return nil, errors.Join(errors.New("insecure cwd namespace lock"), closeNamespaceLock(lock))
	}
	if err := verifyOwner(pathInfo); err != nil {
		return nil, errors.Join(err, closeNamespaceLock(lock))
	}
	return lock, nil
}

func ensureOwnerDirectory(path string) error {
	if err := os.MkdirAll(path, 0700); err != nil {
		return err
	}
	return verifyOwnerNode(path, true, 0700)
}

func verifySocket(path string) error {
	if err := verifyOwnerNode(filepath.Dir(path), true, 0700); err != nil {
		return err
	}
	info, err := lstatNode(path)
	if err != nil || info.Mode()&os.ModeSocket == 0 || info.Mode().Perm() != 0600 {
		return errors.New("insecure cwd ingress socket")
	}
	return verifyOwner(info)
}

func verifyOwnerNode(path string, directory bool, mode os.FileMode) error {
	info, err := os.Lstat(path)
	if err != nil {
		return err
	}
	if info.Mode()&os.ModeSymlink != 0 || info.IsDir() != directory || info.Mode().Perm() != mode {
		return fmt.Errorf("insecure cwd node")
	}
	return verifyOwner(info)
}

func verifyOwner(info os.FileInfo) error {
	owner, ok := fileOwnerUID(info)
	if !ok || owner != currentEffectiveUID() {
		return errors.New("incorrect cwd node owner")
	}
	return nil
}
