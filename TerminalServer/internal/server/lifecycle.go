package server

import (
	"syscall"
	"time"
	"unsafe"
)

// How long a closed terminal's processes have to act on SIGHUP before SIGKILL.
const hangupGrace = 2 * time.Second

// defaultHangupGrace allows tests to shorten the grace period without changing production defaults.
var defaultHangupGrace = hangupGrace

func (s *server) effectiveHangupGrace() time.Duration {
	if s != nil && s.hangupGrace > 0 {
		return s.hangupGrace
	}
	return defaultHangupGrace
}

// Job-control shells place a foreground application in a different process
// group. Closing the terminal must terminate that job as well as its shell.
func (t *terminal) foregroundGroup() int {
	if t.master == nil || t.exited {
		return 0
	}
	var group int32
	raw, err := t.master.SyscallConn()
	if err != nil {
		return 0
	}
	var errno syscall.Errno
	err = raw.Control(func(fd uintptr) {
		_, _, errno = syscall.Syscall(syscall.SYS_IOCTL, fd, syscall.TIOCGPGRP, uintptr(unsafe.Pointer(&group)))
	})
	if err != nil || errno != 0 {
		return 0
	}
	return int(group)
}

func (t *terminal) busy() bool {
	group := t.foregroundGroup()
	return group > 0 && group != t.pid
}

// Hang up first, as closing a terminal window does: the shell saves its state
// and hangs up its background jobs, which a SIGKILL would leave running.
func (t *terminal) terminate() {
	if t.tools != nil {
		t.tools.Close()
	}
	if t.exited {
		return
	}
	groups := []int{t.pid}
	if group := t.foregroundGroup(); group > 0 && group != t.pid {
		groups = append(groups, group)
	}
	for _, group := range groups {
		syscall.Kill(-group, syscall.SIGHUP)
	}
	grace := t.hangupGrace
	if grace <= 0 {
		grace = defaultHangupGrace
	}
	time.AfterFunc(grace, func() {
		for _, group := range groups {
			syscall.Kill(-group, syscall.SIGKILL)
		}
	})
}

// running reports whether any terminal's shell is still alive. Requires s.mu.
func (s *server) running() bool {
	for t := range s.children {
		t.mu.Lock()
		alive := !t.exited
		t.mu.Unlock()
		if alive {
			return true
		}
	}
	return false
}
