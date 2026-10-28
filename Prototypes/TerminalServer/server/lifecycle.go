package main

import (
	"syscall"
	"unsafe"
)

// Job-control shells place a foreground application in a different process
// group. Closing the terminal must terminate that job as well as its shell.
func (t *terminal) foregroundGroup() int {
	if t.master == nil || t.exited {
		return 0
	}
	var group int32
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, t.master.Fd(), syscall.TIOCGPGRP, uintptr(unsafe.Pointer(&group)))
	if errno != 0 {
		return 0
	}
	return int(group)
}

func (t *terminal) busy() bool {
	group := t.foregroundGroup()
	return group > 0 && group != t.pid
}

func (t *terminal) terminate() {
	if t.exited {
		return
	}
	if group := t.foregroundGroup(); group > 0 && group != t.pid {
		syscall.Kill(-group, syscall.SIGKILL)
	}
	syscall.Kill(-t.pid, syscall.SIGKILL)
}
