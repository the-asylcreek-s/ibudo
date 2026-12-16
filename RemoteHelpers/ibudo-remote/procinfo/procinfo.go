// Package procinfo reads process state from the kernel without spawning ps.
package procinfo

import (
	"errors"
	"strings"
)

// parseCwdLink maps the " (deleted)" suffix Linux appends to the /proc/<pid>/cwd target of a
// removed directory.
func parseCwdLink(link string) (string, error) {
	if strings.HasSuffix(link, " (deleted)") {
		return "", ErrCWDDeleted
	}
	return link, nil
}

// ErrArgsTooLarge is returned by Args when the process's arguments and environment do not fit
// the limit the caller set.
var ErrArgsTooLarge = errors.New("process arguments exceed the limit")

// ErrCWDDeleted is returned by Cwd when the process's working directory was removed.
var ErrCWDDeleted = errors.New("process working directory was deleted")

// Info is one process as the kernel reports it at the moment of the read.
type Info struct {
	PID, PPID, PGID int
	UID, EUID       int    // real / effective
	TTY             uint64 // controlling tty rdev; 0 = none
	TPGID           int    // tty foreground pgrp; 0 if no tty
	Start           string // identity of this process incarnation: reused PIDs get a different value; orders lexically (earlier starts first) among processes of one boot
	Inactive        bool   // stopped or zombie
}

// Foreground reports whether the process is in its controlling terminal's foreground group (ps's "+").
func (i Info) Foreground() bool {
	return i.TTY != 0 && i.PGID == i.TPGID
}
