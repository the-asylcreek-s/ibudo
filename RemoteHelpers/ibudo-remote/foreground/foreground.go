// Package foreground tracks the job in a pane's foreground, read from the kernel, and tells
// tool discoverers about changes.
package foreground

import (
	"fmt"
	"io/fs"
	"slices"
	"sort"
	"sync"

	"ibudo-remote/procinfo"
)

// Process is one member of a foreground job.
type Process struct {
	PID   int
	Start string // procinfo.Info.Start: with PID, the identity of this incarnation
	Exe   string // "" when the kernel does not reveal it
}

// Identity is the foreground job of a pane's terminal, as facts the kernel reported.
type Identity struct {
	TTY     uint64
	PGID    int
	Leader  Process   // PID == PGID; zero when the leader has exited
	Members []Process // the whole foreground group, sorted by PID, includes Leader
}

// IsZero reports whether the identity names no job.
func (i Identity) IsZero() bool { return i.PGID == 0 }

func (i Identity) equal(other Identity) bool {
	return i.TTY == other.TTY && i.PGID == other.PGID && slices.Equal(i.Members, other.Members)
}

// Discoverer learns which job is in the foreground. The Identity is the current foreground
// job, which at a prompt is the shell itself; the zero Identity means no job could be named. A
// discoverer must clear its registration whenever its tool is not among Members. Callbacks run
// serially, so a discoverer must do its I/O asynchronously.
type Discoverer interface {
	Foreground(Identity)
}

// Tracker remembers the last Identity and calls its discoverers when it changes.
type Tracker struct {
	mu          sync.Mutex // guards last and discoverers
	last        Identity
	discoverers []Discoverer
	callMu      sync.Mutex // serialises discoverer calls
}

// Add registers a discoverer. It is told the current job at once when one is known, then every
// change. It must not be called from a discoverer's Foreground.
func (t *Tracker) Add(d Discoverer) {
	t.callMu.Lock()
	defer t.callMu.Unlock()
	t.mu.Lock()
	t.discoverers = append(t.discoverers, d)
	last := t.last
	t.mu.Unlock()
	if !last.IsZero() {
		d.Foreground(last)
	}
}

// Update records the current foreground job and, only when it differs from the last one,
// calls each discoverer in the order it was added.
func (t *Tracker) Update(identity Identity) {
	t.callMu.Lock()
	defer t.callMu.Unlock()
	t.mu.Lock()
	if t.last.equal(identity) {
		t.mu.Unlock()
		return
	}
	t.last = identity
	discoverers := slices.Clone(t.discoverers)
	t.mu.Unlock()
	for _, d := range discoverers {
		d.Foreground(identity)
	}
}

// Identify reads the job that fg's process group forms on fg's terminal. A member that
// exits mid-read is absent; a group with no member left is an error.
func Identify(fg procinfo.Info) (Identity, error) {
	infos, err := procinfo.GroupMembers(fg.PGID)
	if err != nil {
		return Identity{}, err
	}
	identity := Identity{TTY: fg.TTY, PGID: fg.PGID}
	for _, info := range infos {
		if info.TTY != fg.TTY {
			continue
		}
		exe, _ := procinfo.Executable(info.PID)
		process := Process{PID: info.PID, Start: info.Start, Exe: exe}
		identity.Members = append(identity.Members, process)
		if info.PID == fg.PGID {
			identity.Leader = process
		}
	}
	if len(identity.Members) == 0 {
		return Identity{}, fmt.Errorf("process group %d: %w", fg.PGID, fs.ErrNotExist)
	}
	sort.Slice(identity.Members, func(i, j int) bool { return identity.Members[i].PID < identity.Members[j].PID })
	return identity, nil
}
