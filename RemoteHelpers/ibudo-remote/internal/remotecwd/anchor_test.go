package remotecwd

import (
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"ibudo-remote/procinfo"
)

const anchorLocator = "202122232425262728292a2b2c2d2e2f"

// fakeKernel stands in for procinfo so tests choose which processes exist.
type fakeKernel struct {
	mu        sync.Mutex
	processes map[int]procinfo.Info
	groups    map[int][]procinfo.Info
}

func newFakeKernel() *fakeKernel {
	return &fakeKernel{processes: map[int]procinfo.Info{}, groups: map[int][]procinfo.Info{}}
}

func (kernel *fakeKernel) set(info procinfo.Info) {
	kernel.mu.Lock()
	defer kernel.mu.Unlock()
	kernel.processes[info.PID] = info
}

func (kernel *fakeKernel) kill(pid int) {
	kernel.mu.Lock()
	defer kernel.mu.Unlock()
	delete(kernel.processes, pid)
}

func (kernel *fakeKernel) read(pid int) (procinfo.Info, error) {
	kernel.mu.Lock()
	defer kernel.mu.Unlock()
	if info, ok := kernel.processes[pid]; ok {
		return info, nil
	}
	return procinfo.Info{}, fs.ErrNotExist
}

func (kernel *fakeKernel) members(pgid int) ([]procinfo.Info, error) {
	kernel.mu.Lock()
	defer kernel.mu.Unlock()
	return kernel.groups[pgid], nil
}

func (kernel *fakeKernel) attach(store *anchorStore) {
	store.readProcess = kernel.read
	store.groupMembers = kernel.members
}

func shellProcess(pid int) procinfo.Info {
	return procinfo.Info{PID: pid, PPID: 1, PGID: pid, UID: os.Geteuid(), EUID: os.Geteuid(), TTY: 7, TPGID: pid, Start: "100.000001"}
}

func newTestStore(t *testing.T) (*anchorStore, *fakeKernel) {
	t.Helper()
	store := newAnchorStore(DefaultNamespace(t.TempDir()))
	kernel := newFakeKernel()
	kernel.attach(store)
	return store, kernel
}

func TestAnchorRecordRoundTripAndPermissions(t *testing.T) {
	t.Parallel()
	store, kernel := newTestStore(t)
	info := shellProcess(4242)
	kernel.set(info)
	if err := store.register(anchorLocator, info); err != nil {
		t.Fatal(err)
	}
	directory, err := os.Stat(store.directory)
	if err != nil || directory.Mode().Perm() != 0700 {
		t.Fatalf("directory: %v %v", directory, err)
	}
	file, err := os.Stat(store.path(anchorLocator))
	if err != nil || file.Mode().Perm() != 0600 || verifyOwner(file) != nil {
		t.Fatalf("file: %v %v", file, err)
	}
	if filepath.Base(store.directory) != "shell-anchors-v1" || filepath.Dir(store.directory) != filepath.Dir(filepath.Dir(store.path(anchorLocator))) {
		t.Fatalf("unexpected location %s", store.directory)
	}
	data, _ := os.ReadFile(store.path(anchorLocator))
	var raw map[string]any
	if err := json.Unmarshal(data, &raw); err != nil || len(raw) != 7 || raw["v"] != float64(1) || raw["locator"] != anchorLocator || raw["pid"] != float64(4242) || raw["start"] != info.Start || raw["ttyDev"] != float64(7) {
		t.Fatalf("record %s (%v)", data, err)
	}
	record, live, err := store.load(anchorLocator)
	if err != nil || record.PID != 4242 || live.PID != 4242 || record.RegisteredAt == 0 {
		t.Fatalf("load: %+v %+v %v", record, live, err)
	}
	if _, _, err := store.load("ffffffffffffffffffffffffffffffff"); !errors.Is(err, ErrNoAnchor) {
		t.Fatalf("unknown locator: %v", err)
	}
	if _, _, err := (*anchorStore)(nil).load(anchorLocator); !errors.Is(err, ErrNoAnchor) {
		t.Fatalf("nil store: %v", err)
	}
}

func TestAnchorRecordSymlinkIsNeverFollowed(t *testing.T) {
	t.Parallel()
	store, kernel := newTestStore(t)
	info := shellProcess(4242)
	kernel.set(info)
	if err := store.register(anchorLocator, info); err != nil {
		t.Fatal(err)
	}
	target := filepath.Join(t.TempDir(), "target")
	if err := os.Rename(store.path(anchorLocator), target); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, store.path(anchorLocator)); err != nil {
		t.Fatal(err)
	}
	if _, _, err := store.load(anchorLocator); err == nil || errors.Is(err, ErrNoAnchor) {
		t.Fatalf("symlinked record accepted or hidden: %v", err)
	}
	if _, err := os.Stat(target); err != nil {
		t.Fatalf("symlink target touched: %v", err)
	}
}

func TestAnchorRecordRejectsWrongModeAndOversize(t *testing.T) {
	t.Parallel()
	store, kernel := newTestStore(t)
	info := shellProcess(4242)
	kernel.set(info)
	if err := store.register(anchorLocator, info); err != nil {
		t.Fatal(err)
	}
	path := store.path(anchorLocator)
	if err := os.Chmod(path, 0644); err != nil {
		t.Fatal(err)
	}
	if _, _, err := store.load(anchorLocator); err == nil || errors.Is(err, ErrNoAnchor) {
		t.Fatalf("group-readable record accepted: %v", err)
	}
	if err := os.WriteFile(path, []byte(strings.Repeat("x", maximumAnchorBytes+1)), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(path, 0600); err != nil {
		t.Fatal(err)
	}
	if _, _, err := store.load(anchorLocator); err == nil || errors.Is(err, ErrNoAnchor) {
		t.Fatalf("oversize record accepted: %v", err)
	}
	if err := os.Chmod(store.directory, 0755); err != nil {
		t.Fatal(err)
	}
	if _, _, err := store.load(anchorLocator); err == nil {
		t.Fatal("open directory accepted")
	}
}

func TestAnchorRecordIsInvalidatedWhenTheProcessChanged(t *testing.T) {
	t.Parallel()
	for name, change := range map[string]func(*fakeKernel, procinfo.Info){
		"pid gone":        func(kernel *fakeKernel, info procinfo.Info) { kernel.kill(info.PID) },
		"pid reused":      func(kernel *fakeKernel, info procinfo.Info) { info.Start = "200.000001"; kernel.set(info) },
		"tty changed":     func(kernel *fakeKernel, info procinfo.Info) { info.TTY = 8; kernel.set(info) },
		"uid changed":     func(kernel *fakeKernel, info procinfo.Info) { info.UID++; kernel.set(info) },
		"tty lost":        func(kernel *fakeKernel, info procinfo.Info) { info.TTY, info.TPGID = 0, 0; kernel.set(info) },
		"start reformat":  func(kernel *fakeKernel, info procinfo.Info) { info.Start = "100.1"; kernel.set(info) },
		"different pid":   func(kernel *fakeKernel, info procinfo.Info) { kernel.kill(info.PID); info.PID++; kernel.set(info) },
		"zero start left": func(kernel *fakeKernel, info procinfo.Info) { info.Start = ""; kernel.set(info) },
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			store, kernel := newTestStore(t)
			info := shellProcess(4242)
			kernel.set(info)
			if err := store.register(anchorLocator, info); err != nil {
				t.Fatal(err)
			}
			change(kernel, info)
			if _, _, err := store.load(anchorLocator); !errors.Is(err, ErrAnchorStale) {
				t.Fatalf("err=%v", err)
			}
			if _, err := os.Lstat(store.path(anchorLocator)); !os.IsNotExist(err) {
				t.Fatalf("stale record kept: %v", err)
			}
			if _, _, err := store.load(anchorLocator); !errors.Is(err, ErrNoAnchor) {
				t.Fatalf("second load: %v", err)
			}
		})
	}
}

func TestAnchorRecordForAnotherLocatorIsStale(t *testing.T) {
	t.Parallel()
	store, kernel := newTestStore(t)
	info := shellProcess(4242)
	kernel.set(info)
	if err := store.register(anchorLocator, info); err != nil {
		t.Fatal(err)
	}
	data, _ := os.ReadFile(store.path(anchorLocator))
	moved := strings.Replace(string(data), anchorLocator, "ffffffffffffffffffffffffffffffff", 1)
	if err := os.WriteFile(store.path(anchorLocator), []byte(moved), 0600); err != nil {
		t.Fatal(err)
	}
	if _, _, err := store.load(anchorLocator); !errors.Is(err, ErrAnchorStale) {
		t.Fatalf("err=%v", err)
	}
}

func TestAnchorReplacementRules(t *testing.T) {
	t.Parallel()
	store, kernel := newTestStore(t)
	first, second := shellProcess(100), shellProcess(200)
	kernel.set(first)
	kernel.set(second)
	if err := store.register(anchorLocator, first); err != nil {
		t.Fatal(err)
	}
	if err := store.register(anchorLocator, first); err != nil {
		t.Fatalf("same pid again: %v", err)
	}
	if err := store.register(anchorLocator, second); err == nil {
		t.Fatal("a live anchor was replaced by another pid")
	}
	if record, _, err := store.load(anchorLocator); err != nil || record.PID != 100 {
		t.Fatalf("record after refused replacement: %+v %v", record, err)
	}
	kernel.kill(first.PID)
	if err := store.register(anchorLocator, second); err != nil {
		t.Fatalf("replacement after the anchor died: %v", err)
	}
	if record, _, err := store.load(anchorLocator); err != nil || record.PID != 200 {
		t.Fatalf("record after replacement: %+v %v", record, err)
	}
	entries, _ := os.ReadDir(store.directory)
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), ".anchor-") {
			t.Fatalf("temporary residue %s", entry.Name())
		}
	}
}

func TestForegroundPrefersTheLeaderElseEarliestStartOnTheSameTTY(t *testing.T) {
	t.Parallel()
	member := func(pid int, start string, tty uint64) procinfo.Info {
		return procinfo.Info{PID: pid, PGID: 50, TTY: tty, Start: start}
	}
	if got, ok := selectForeground([]procinfo.Info{member(61, "100.000002", 7), member(50, "100.000009", 7), member(60, "100.000001", 7)}, 50, 7); !ok || got.PID != 50 {
		t.Fatalf("leader present: %+v %v", got, ok)
	}
	if got, ok := selectForeground([]procinfo.Info{member(61, "100.000010", 7), member(60, "100.000002", 7), member(62, "99.999999", 9)}, 50, 7); !ok || got.PID != 60 {
		t.Fatalf("leader exited: %+v %v", got, ok)
	}
	if _, ok := selectForeground([]procinfo.Info{member(60, "100.000002", 9)}, 50, 7); ok {
		t.Fatal("member on another tty selected")
	}
	if _, ok := selectForeground(nil, 50, 7); ok {
		t.Fatal("empty group selected")
	}
}

func TestForegroundReadsRecordAndKernelOnly(t *testing.T) {
	t.Parallel()
	store, kernel := newTestStore(t)
	anchor := shellProcess(4242)
	kernel.set(anchor)
	if _, err := store.foreground(anchorLocator); !errors.Is(err, ErrNoAnchor) {
		t.Fatalf("before registration: %v", err)
	}
	if err := store.register(anchorLocator, anchor); err != nil {
		t.Fatal(err)
	}
	kernel.groups[4242] = []procinfo.Info{anchor}
	if got, err := store.foreground(anchorLocator); err != nil || got.PID != 4242 {
		t.Fatalf("shell is foreground: %+v %v", got, err)
	}
	// A command takes the terminal: the anchor now reports another foreground group.
	anchor.TPGID = 5000
	kernel.set(anchor)
	kernel.groups[5000] = []procinfo.Info{
		{PID: 5001, PGID: 5000, TTY: 7, Start: "100.000020"},
		{PID: 5000, PGID: 5000, TTY: 7, Start: "100.000010"},
	}
	if got, err := store.foreground(anchorLocator); err != nil || got.PID != 5000 {
		t.Fatalf("command is foreground: %+v %v", got, err)
	}
	kernel.groups[5000] = nil
	if _, err := store.foreground(anchorLocator); !errors.Is(err, ErrNoForeground) {
		t.Fatalf("empty group: %v", err)
	}
	store.groupMembers = func(int) ([]procinfo.Info, error) { return nil, errors.New("group changed while reading") }
	if _, err := store.foreground(anchorLocator); err == nil || ForegroundErrorCode(err) != "foreground_unavailable" {
		t.Fatalf("failed group read: %v", err)
	}
	store.groupMembers = kernel.members
	anchor.TPGID = 0
	kernel.set(anchor)
	if _, err := store.foreground(anchorLocator); !errors.Is(err, ErrNoForeground) {
		t.Fatalf("no tty foreground: %v", err)
	}
	kernel.kill(4242)
	if _, err := store.foreground(anchorLocator); !errors.Is(err, ErrAnchorStale) {
		t.Fatalf("dead anchor: %v", err)
	}
}

func TestForegroundErrorCodes(t *testing.T) {
	t.Parallel()
	for err, code := range map[error]string{ErrNoAnchor: "no_anchor", ErrAnchorStale: "anchor_stale", ErrNoForeground: "no_foreground", errors.New("x"): "foreground_unavailable", errors.Join(ErrNoForeground, errors.New("x")): "no_foreground"} {
		if got := ForegroundErrorCode(err); got != code {
			t.Errorf("%v: %s, want %s", err, got, code)
		}
	}
}

func TestPruneDropsDeadRecordsAndKeepsLiveOnes(t *testing.T) {
	t.Parallel()
	store, kernel := newTestStore(t)
	live, dead := shellProcess(100), shellProcess(200)
	kernel.set(live)
	kernel.set(dead)
	deadLocator := "000102030405060708090a0b0c0d0e0f"
	if err := store.register(anchorLocator, live); err != nil {
		t.Fatal(err)
	}
	if err := store.register(deadLocator, dead); err != nil {
		t.Fatal(err)
	}
	kernel.kill(dead.PID)
	store.revalidate(anchorLocator)
	if _, err := os.Lstat(store.path(deadLocator)); !os.IsNotExist(err) {
		t.Fatalf("dead record kept: %v", err)
	}
	if _, err := os.Lstat(store.path(anchorLocator)); err != nil {
		t.Fatalf("live record removed: %v", err)
	}
}

func eventuallyAnchor(t *testing.T, what string, condition func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !condition() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(3 * time.Millisecond)
	}
}
