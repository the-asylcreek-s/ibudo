package ingress

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"syscall"
	"time"
)

const ToolChannelName = "tool-channel"

const socketName = "remote-tool-v1.sock"

// MaxCleanupProbes bounds startup work: each probe is a dial with a 25 ms timeout.
const MaxCleanupProbes = 64

var recognized = regexp.MustCompile(`^ibudo-ingress-[0-9a-f]{32}$`)

type Entry struct {
	Directory string
	Path      string
	listener  *net.UnixListener
}

func Create(base string) (*Entry, error) {
	random := make([]byte, 16)
	if _, err := rand.Read(random); err != nil {
		return nil, err
	}
	directory := filepath.Join(base, "ibudo-ingress-"+hex.EncodeToString(random))
	if err := os.Mkdir(directory, 0700); err != nil {
		return nil, err
	}
	entry := &Entry{Directory: directory, Path: filepath.Join(directory, socketName)}
	listener, err := listen(entry.Path)
	if err != nil {
		_ = os.Remove(directory)
		return nil, err
	}
	entry.listener = listener
	if err := entry.verify(); err != nil {
		_ = entry.Close()
		return nil, err
	}
	return entry, nil
}

func listen(path string) (*net.UnixListener, error) {
	if _, err := os.Lstat(path); err == nil {
		return nil, errors.New("stale ingress path")
	} else if !os.IsNotExist(err) {
		return nil, err
	}
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		return nil, err
	}
	if err := os.Chmod(path, 0600); err != nil {
		_ = listener.Close()
		_ = os.Remove(path)
		return nil, err
	}
	return listener, nil
}

func (entry *Entry) verify() error {
	directory, err := os.Lstat(entry.Directory)
	if err != nil || !directory.IsDir() || directory.Mode().Perm() != 0700 {
		return errors.New("insecure ingress directory")
	}
	socket, err := os.Lstat(entry.Path)
	if err != nil || socket.Mode()&os.ModeSocket == 0 || socket.Mode().Perm() != 0600 {
		return errors.New("insecure ingress socket")
	}
	uid := uint32(os.Geteuid())
	for _, info := range []os.FileInfo{directory, socket} {
		stat, ok := info.Sys().(*syscall.Stat_t)
		if !ok || stat.Uid != uid {
			return errors.New("incorrect ingress owner")
		}
	}
	return nil
}

func (entry *Entry) Close() error {
	first := entry.Invalidate()
	if err := entry.Unlink(); err != nil && first == nil {
		first = err
	}
	return first
}

func (entry *Entry) Invalidate() error {
	if entry.listener == nil {
		return nil
	}
	entry.listener.SetUnlinkOnClose(false)
	if err := entry.listener.Close(); err != nil && !errors.Is(err, net.ErrClosed) {
		return err
	}
	return nil
}

func (entry *Entry) Unlink() error {
	var first error
	if err := os.Remove(filepath.Join(entry.Directory, ToolChannelName)); err != nil && !os.IsNotExist(err) {
		first = err
	}
	if err := os.Remove(entry.Path); err != nil && !os.IsNotExist(err) && first == nil {
		first = err
	}
	if err := os.Remove(entry.Directory); err != nil && !os.IsNotExist(err) && first == nil {
		first = err
	}
	return first
}

func (entry *Entry) Accept() (*net.UnixConn, error) {
	return entry.listener.AcceptUnix()
}

func CleanupStale(base string, limit int) (int, error) {
	return cleanupStaleWithProbe(base, limit, time.Minute, func(path string) error {
		connection, err := net.DialTimeout("unix", path, 25*time.Millisecond)
		if err == nil {
			_ = connection.Close()
		}
		return err
	})
}

func cleanupStaleWithProbe(base string, limit int, emptyMinAge time.Duration, probe func(string) error) (int, error) {
	if limit < 0 || limit > MaxCleanupProbes {
		return 0, errors.New("invalid cleanup limit")
	}
	entries, err := os.ReadDir(base)
	if err != nil {
		return 0, err
	}
	removed := 0
	probes := 0
	for _, candidate := range entries {
		if !candidate.IsDir() || !recognized.MatchString(candidate.Name()) {
			continue
		}
		path := filepath.Join(base, candidate.Name())
		if filepath.Dir(path) != filepath.Clean(base) {
			return removed, fmt.Errorf("unsafe cleanup path")
		}
		directory, err := os.Lstat(path)
		if err != nil || !directory.IsDir() || directory.Mode().Perm() != 0700 {
			continue
		}
		directoryStat, ok := directory.Sys().(*syscall.Stat_t)
		if !ok || directoryStat.Uid != uint32(os.Geteuid()) {
			continue
		}
		children, err := os.ReadDir(path)
		if err != nil || len(children) > 2 {
			continue
		}
		if len(children) == 0 {
			// Left by a process killed between Mkdir and listen, or after Unlink removed the
			// socket. The age guard keeps this from racing a Create that has not listened yet.
			// os.Remove fails on a directory that gained a child in the meantime.
			if time.Since(directory.ModTime()) >= emptyMinAge && os.Remove(path) == nil {
				removed++
			}
			continue
		}
		validChildren := true
		for _, child := range children {
			if child.Name() == socketName {
				continue
			}
			if child.Name() != ToolChannelName {
				validChildren = false
				break
			}
			info, err := os.Lstat(filepath.Join(path, child.Name()))
			if err != nil || !info.Mode().IsRegular() || info.Mode().Perm() != 0600 {
				validChildren = false
				break
			}
			stat, ok := info.Sys().(*syscall.Stat_t)
			if !ok || stat.Uid != uint32(os.Geteuid()) {
				validChildren = false
				break
			}
		}
		if !validChildren {
			continue
		}
		socketPath := filepath.Join(path, socketName)
		socket, err := os.Lstat(socketPath)
		if err != nil || socket.Mode()&os.ModeSocket == 0 || socket.Mode().Perm() != 0600 {
			continue
		}
		socketStat, ok := socket.Sys().(*syscall.Stat_t)
		if !ok || socketStat.Uid != uint32(os.Geteuid()) {
			continue
		}
		if probes == limit {
			break
		}
		probes++
		probeError := probe(socketPath)
		if probeError == nil {
			continue
		}
		if !errors.Is(probeError, syscall.ECONNREFUSED) {
			continue
		}
		if err := os.Remove(filepath.Join(path, ToolChannelName)); err != nil && !os.IsNotExist(err) {
			return removed, err
		}
		if err := os.Remove(socketPath); err != nil {
			return removed, err
		}
		if err := os.Remove(path); err != nil {
			return removed, err
		}
		removed++
	}
	return removed, nil
}
