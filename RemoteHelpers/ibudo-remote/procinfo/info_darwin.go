//go:build darwin

package procinfo

import (
	"fmt"
	"io/fs"
	"strconv"
	"syscall"
	"unsafe"
)

// Offsets into struct kinfo_proc (identical on arm64 and amd64 macOS).
const (
	kinfoProcSize     = 648
	kinfoStartSecOff  = 0 // extern_proc.p_starttime.tv_sec (8 bytes)
	kinfoStartUsecOff = 8 // extern_proc.p_starttime.tv_usec (4 bytes)
	kinfoFlagOff      = 32
	kinfoStatOff      = 36 // 1 byte
	kinfoPIDOff       = 40
	kinfoRUIDOff      = 392 // eproc.e_pcred.p_ruid
	kinfoEUIDOff      = 420 // eproc.e_ucred.cr_uid
	kinfoPPIDOff      = 560
	kinfoPGIDOff      = 564
	kinfoTDevOff      = 572
	kinfoTPGIDOff     = 576

	procControlTTY = 0x2 // P_CONTROLT
	statStop       = 4   // SSTOP
	statZombie     = 5   // SZOMB
	noDevice       = -1  // NODEV
)

// Read reads pid with sysctl KERN_PROC_PID.
func Read(pid int) (Info, error) {
	notFound := fmt.Errorf("process %d: %w", pid, fs.ErrNotExist)
	if pid <= 0 || pid > 2147483647 {
		return Info{}, notFound
	}
	mib := [4]int32{1 /* CTL_KERN */, 14 /* KERN_PROC */, 1 /* KERN_PROC_PID */, int32(pid)}
	var buffer [kinfoProcSize]byte
	size := uintptr(len(buffer))
	if _, _, errno := syscall.Syscall6(syscall.SYS___SYSCTL, uintptr(unsafe.Pointer(&mib[0])), 4,
		uintptr(unsafe.Pointer(&buffer[0])), uintptr(unsafe.Pointer(&size)), 0, 0); errno != 0 || size != kinfoProcSize {
		return Info{}, notFound
	}
	field := func(offset int) int32 { return *(*int32)(unsafe.Pointer(&buffer[offset])) }
	if int(field(kinfoPIDOff)) != pid {
		return Info{}, notFound
	}
	info := Info{
		PID:  pid,
		PPID: int(field(kinfoPPIDOff)),
		PGID: int(field(kinfoPGIDOff)),
		UID:  int(field(kinfoRUIDOff)),
		EUID: int(field(kinfoEUIDOff)),
		Start: strconv.FormatInt(*(*int64)(unsafe.Pointer(&buffer[kinfoStartSecOff])), 10) + "." +
			strconv.FormatInt(int64(field(kinfoStartUsecOff)), 10),
		Inactive: buffer[kinfoStatOff] == statStop || buffer[kinfoStatOff] == statZombie,
	}
	if tdev := field(kinfoTDevOff); field(kinfoFlagOff)&procControlTTY != 0 && tdev != noDevice {
		info.TTY = uint64(uint32(tdev))
		info.TPGID = int(field(kinfoTPGIDOff))
	}
	return info, nil
}
