package remotecwd

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"net"
	"os"
	"path/filepath"
	"syscall"
	"time"

	"ibudo-remote/procinfo"
)

var (
	ErrNoAnchor     = errors.New("no shell anchor")
	ErrAnchorStale  = errors.New("shell anchor is stale")
	ErrNoForeground = errors.New("no foreground process")
)

const (
	anchorDirectoryName = "shell-anchors-v1"
	maximumAnchorBytes  = 1024
	anchorPruneLimit    = 64
)

type anchorSubmission struct {
	PID int `json:"pid"`
}

// anchorRecord identifies the pane's session leader. It is only a claim about the kernel: every
// read checks it against the live process.
type anchorRecord struct {
	Version      int    `json:"v"`
	Locator      string `json:"locator"`
	PID          int    `json:"pid"`
	Start        string `json:"start"`
	TTYDev       uint64 `json:"ttyDev"`
	UID          int    `json:"uid"`
	RegisteredAt int64  `json:"registeredAt"`
}

func (record anchorRecord) matches(info procinfo.Info) bool {
	return info.PID == record.PID && info.Start == record.Start && info.TTY == record.TTYDev && info.UID == record.UID
}

// anchorStore keeps one record per locator next to the CWD namespace.
type anchorStore struct {
	directory    string
	readProcess  func(int) (procinfo.Info, error)
	groupMembers func(int) ([]procinfo.Info, error)
}

func newAnchorStore(namespace string) *anchorStore {
	if !filepath.IsAbs(namespace) {
		return nil
	}
	return &anchorStore{directory: filepath.Join(filepath.Dir(namespace), anchorDirectoryName), readProcess: procinfo.Read, groupMembers: procinfo.GroupMembers}
}

func (store *anchorStore) path(locator string) string { return filepath.Join(store.directory, locator) }

// load returns the record for locator and its live process, deleting the record when the
// process it names is gone or changed.
func (store *anchorStore) load(locator string) (anchorRecord, procinfo.Info, error) {
	if store == nil || !locatorPattern.MatchString(locator) {
		return anchorRecord{}, procinfo.Info{}, ErrNoAnchor
	}
	record, content, err := store.readRecord(locator)
	if err != nil {
		return anchorRecord{}, procinfo.Info{}, err
	}
	info, err := store.readProcess(record.PID)
	if err != nil || !record.matches(info) {
		store.removeIfMatches(locator, content)
		return anchorRecord{}, procinfo.Info{}, ErrAnchorStale
	}
	return record, info, nil
}

func (store *anchorStore) readRecord(locator string) (anchorRecord, []byte, error) {
	if err := verifyOwnerNode(store.directory, true, 0700); err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return anchorRecord{}, nil, ErrNoAnchor
		}
		return anchorRecord{}, nil, err
	}
	path := store.path(locator)
	if err := verifyOwnerNode(path, false, 0600); err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return anchorRecord{}, nil, ErrNoAnchor
		}
		return anchorRecord{}, nil, err
	}
	file, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NONBLOCK|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return anchorRecord{}, nil, errors.New("invalid shell anchor")
	}
	defer file.Close()
	fileInfo, err := file.Stat()
	if err != nil || !fileInfo.Mode().IsRegular() || fileInfo.Mode().Perm() != 0600 || verifyOwner(fileInfo) != nil {
		return anchorRecord{}, nil, errors.New("invalid shell anchor")
	}
	data, err := io.ReadAll(io.LimitReader(file, maximumAnchorBytes+1))
	if err != nil || len(data) == 0 || len(data) > maximumAnchorBytes {
		return anchorRecord{}, nil, errors.New("invalid shell anchor")
	}
	var record anchorRecord
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&record) != nil || record.Version != 1 || record.PID <= 0 || record.Start == "" {
		return anchorRecord{}, nil, errors.New("invalid shell anchor")
	}
	if record.Locator != locator {
		store.removeIfMatches(locator, data)
		return anchorRecord{}, nil, ErrAnchorStale
	}
	return record, data, nil
}

// removeIfMatches deletes the record only while it still holds content, so a stale reader
// cannot remove a newer registration. It skips when another process holds the namespace lock.
func (store *anchorStore) removeIfMatches(locator string, content []byte) {
	_ = removePublicationIfMatches(store.path(locator), string(content))
}

// register records info as the anchor for locator. A live record for another process is kept.
func (store *anchorStore) register(locator string, info procinfo.Info) error {
	if store == nil || !locatorPattern.MatchString(locator) {
		return errors.New("shell anchors unavailable")
	}
	if err := ensureOwnerDirectory(store.directory); err != nil {
		return err
	}
	return withPublicationNamespaceLock(store.directory, func() error {
		if record, _, err := store.load(locator); err == nil {
			if record.PID == info.PID {
				return nil
			}
			return errors.New("shell anchor already registered")
		}
		data, err := json.Marshal(anchorRecord{Version: 1, Locator: locator, PID: info.PID, Start: info.Start, TTYDev: info.TTY, UID: info.UID, RegisteredAt: time.Now().Unix()})
		if err != nil {
			return err
		}
		temporary, err := os.CreateTemp(store.directory, ".anchor-*")
		if err != nil {
			return err
		}
		temporaryPath := temporary.Name()
		fail := func(err error) error { return errors.Join(err, temporary.Close(), os.Remove(temporaryPath)) }
		if err := temporary.Chmod(0600); err != nil {
			return fail(err)
		}
		if _, err := temporary.Write(data); err != nil {
			return fail(err)
		}
		if err := temporary.Close(); err != nil {
			return errors.Join(err, os.Remove(temporaryPath))
		}
		if err := os.Rename(temporaryPath, store.path(locator)); err != nil {
			return errors.Join(err, os.Remove(temporaryPath))
		}
		return nil
	})
}

// revalidate checks the record for locator and drops dead records, examining a bounded number.
func (store *anchorStore) revalidate(locator string) {
	if store == nil {
		return
	}
	_, _, _ = store.load(locator)
	entries, err := os.ReadDir(store.directory)
	if err != nil {
		return
	}
	for index, entry := range entries {
		if index >= anchorPruneLimit {
			return
		}
		if name := entry.Name(); name != locator && locatorPattern.MatchString(name) {
			_, _, _ = store.load(name)
		}
	}
}

// Foreground returns the process in the foreground group of the pane's terminal. It reads only
// the anchor record and the kernel.
func (service *Service) Foreground(locator string) (procinfo.Info, error) {
	return service.anchors.foreground(locator)
}

func (store *anchorStore) foreground(locator string) (procinfo.Info, error) {
	selected, _, err := store.foregroundWithShell(locator)
	return selected, err
}

// foregroundWithShell is foreground plus the pid of the anchored shell.
func (store *anchorStore) foregroundWithShell(locator string) (procinfo.Info, int, error) {
	record, anchor, err := store.load(locator)
	if err != nil {
		return procinfo.Info{}, 0, err
	}
	if anchor.TTY == 0 || anchor.TPGID <= 0 {
		return procinfo.Info{}, 0, ErrNoForeground
	}
	// A failed read says nothing about the foreground, so it must not report "shell is foreground".
	members, err := store.groupMembers(anchor.TPGID)
	if err != nil {
		return procinfo.Info{}, 0, err
	}
	selected, ok := selectForeground(members, anchor.TPGID, anchor.TTY)
	if !ok {
		return procinfo.Info{}, 0, ErrNoForeground
	}
	return selected, record.PID, nil
}

// selectForeground picks the group leader, or the earliest-started member once the leader exited.
func selectForeground(members []procinfo.Info, pgid int, tty uint64) (procinfo.Info, bool) {
	var selected procinfo.Info
	found := false
	for _, member := range members {
		if member.PGID != pgid || member.TTY != tty {
			continue
		}
		if member.PID == pgid {
			return member, true
		}
		// Linux start times share clock ticks; the lower PID breaks ties.
		if !found || member.Start < selected.Start || member.Start == selected.Start && member.PID < selected.PID {
			selected, found = member, true
		}
	}
	return selected, found
}

func (service *Service) handleAnchor(connection *net.UnixConn, generation uint64, locator string, pid int) {
	if service.anchors == nil {
		return
	}
	service.mu.Lock()
	if !service.configured || service.generation != generation || !service.channel.EqualLocator(locator) {
		service.mu.Unlock()
		return
	}
	info, err := service.anchors.readProcess(pid)
	if err == nil && validAnchorProcess(info) {
		err = service.anchors.register(locator, info)
	} else {
		err = errors.New("invalid shell anchor process")
	}
	service.mu.Unlock()
	if err != nil {
		return
	}
	_ = writeWire(connection, reporterAcknowledgement{ProtocolVersion: wireVersion, ConfigurationGeneration: generation, AnchorRegistered: true})
}

func validAnchorProcess(info procinfo.Info) bool {
	euid := os.Geteuid()
	return info.UID == euid && info.EUID == euid && info.Start != "" && info.TTY != 0 && info.TPGID > 0
}
