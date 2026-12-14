//go:build darwin

package remotetool

import (
	"syscall"
	"unsafe"
)

// Offsets into struct kinfo_proc (identical on arm64 and amd64 macOS):
// extern_proc.p_flag/p_stat/p_pid, then eproc's ucred uid, ppid, pgid and tpgid.
const (
	kinfoProcSize   = 648
	kinfoFlagOffset = 32
	kinfoPIDOffset  = 40
	kinfoUIDOffset  = 420
	kinfoPPIDOffset = 560
	kinfoPGIDOffset = 564
	kinfoTPGIDOff   = 576
	procControlTTY  = 0x2 // P_CONTROLT
)

// observeProcesses reads each process with sysctl KERN_PROC_PID instead of spawning ps.
// A process that does not exist is absent from the result.
func observeProcesses(pids []int) (map[int]observedProcess, bool) {
	processes := make(map[int]observedProcess, len(pids))
	for _, pid := range pids {
		if process, ok := kernProc(pid); ok {
			processes[pid] = process
		}
	}
	return processes, true
}

func kernProc(pid int) (observedProcess, bool) {
	mib := [4]int32{1 /* CTL_KERN */, 14 /* KERN_PROC */, 1 /* KERN_PROC_PID */, int32(pid)}
	var buffer [kinfoProcSize]byte
	size := uintptr(len(buffer))
	if _, _, errno := syscall.Syscall6(syscall.SYS___SYSCTL, uintptr(unsafe.Pointer(&mib[0])), 4,
		uintptr(unsafe.Pointer(&buffer[0])), uintptr(unsafe.Pointer(&size)), 0, 0); errno != 0 || size != kinfoProcSize {
		return observedProcess{}, false
	}
	field := func(offset int) int32 { return *(*int32)(unsafe.Pointer(&buffer[offset])) }
	if int(field(kinfoPIDOffset)) != pid {
		return observedProcess{}, false
	}
	// ps marks "+" for a process with a controlling terminal whose group is the terminal's foreground group.
	foreground := field(kinfoFlagOffset)&procControlTTY != 0 && field(kinfoPGIDOffset) == field(kinfoTPGIDOff)
	return observedProcess{parent: int(field(kinfoPPIDOffset)), owner: int(field(kinfoUIDOffset)), foreground: foreground}, true
}
