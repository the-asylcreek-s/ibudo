//go:build darwin

package procinfo

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io/fs"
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

	ctlKern      = 1  // CTL_KERN
	kernProc     = 14 // KERN_PROC
	kernProcPID  = 1  // KERN_PROC_PID
	kernProcPGRP = 2  // KERN_PROC_PGRP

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
	mib := [4]int32{ctlKern, kernProc, kernProcPID, int32(pid)}
	var buffer [kinfoProcSize]byte
	size := uintptr(len(buffer))
	if err := sysctl(mib[:], &buffer[0], &size); err != nil || size != kinfoProcSize {
		return Info{}, notFound
	}
	info := parseKinfo(buffer[:])
	if info.PID != pid {
		return Info{}, notFound
	}
	return info, nil
}

// GroupMembers lists the processes in process group pgid with sysctl KERN_PROC_PGRP.
func GroupMembers(pgid int) ([]Info, error) {
	if pgid <= 0 || pgid > 2147483647 {
		return nil, fmt.Errorf("process group %d: %w", pgid, fs.ErrNotExist)
	}
	mib := [4]int32{ctlKern, kernProc, kernProcPGRP, int32(pgid)}
	for attempt := 0; attempt < 3; attempt++ {
		var size uintptr
		if err := sysctl(mib[:], nil, &size); err != nil {
			return nil, err
		}
		// Room for members forked between the size query and the read.
		buffer := make([]byte, size+4*kinfoProcSize)
		size = uintptr(len(buffer))
		if err := sysctl(mib[:], &buffer[0], &size); err != nil {
			if err == syscall.ENOMEM {
				continue
			}
			return nil, err
		}
		members := make([]Info, 0, size/kinfoProcSize)
		for offset := 0; offset+kinfoProcSize <= int(size); offset += kinfoProcSize {
			if info := parseKinfo(buffer[offset : offset+kinfoProcSize]); info.PGID == pgid {
				members = append(members, info)
			}
		}
		return members, nil
	}
	return nil, errors.New("process group changed while reading")
}

func sysctl(mib []int32, out *byte, size *uintptr) error {
	if _, _, errno := syscall.Syscall6(syscall.SYS___SYSCTL, uintptr(unsafe.Pointer(&mib[0])), uintptr(len(mib)),
		uintptr(unsafe.Pointer(out)), uintptr(unsafe.Pointer(size)), 0, 0); errno != 0 {
		return errno
	}
	return nil
}

func parseKinfo(buffer []byte) Info {
	field := func(offset int) int32 { return *(*int32)(unsafe.Pointer(&buffer[offset])) }
	info := Info{
		PID:  int(field(kinfoPIDOff)),
		PPID: int(field(kinfoPPIDOff)),
		PGID: int(field(kinfoPGIDOff)),
		UID:  int(field(kinfoRUIDOff)),
		EUID: int(field(kinfoEUIDOff)),
		// Zero-padded so Start values order lexically.
		Start:    fmt.Sprintf("%d.%06d", *(*int64)(unsafe.Pointer(&buffer[kinfoStartSecOff])), field(kinfoStartUsecOff)),
		Inactive: buffer[kinfoStatOff] == statStop || buffer[kinfoStatOff] == statZombie,
	}
	if tdev := field(kinfoTDevOff); field(kinfoFlagOff)&procControlTTY != 0 && tdev != noDevice {
		info.TTY = uint64(uint32(tdev))
		info.TPGID = int(field(kinfoTPGIDOff))
	}
	return info
}

// Layout of struct proc_vnodepathinfo, checked against <sys/proc_info.h>: two struct
// vnode_info_path (pvi_cdir, pvi_rdir), each a 152-byte struct vnode_info (a 136-byte
// vinfo_stat, then type, pad and fsid) followed by a MAXPATHLEN path.
const (
	procPIDVNODEPathInfo = 9 // PROC_PIDVNODEPATHINFO
	vnodePathInfoSize    = 2352
	cdirInoOffset        = 8 // pvi_cdir.vip_vi.vi_stat.vst_ino (8 bytes)
	cdirPathOffset       = 152
	cdirPathSize         = 1024
)

// Cwd asks the kernel for the process's working directory with PROC_PIDVNODEPATHINFO. The
// kernel keeps answering with the directory's last name after it was removed, so the path only
// counts while it still names the directory the process is in: a removed directory, or one
// recreated under the same name, is ErrCWDDeleted.
func Cwd(pid int) (string, error) {
	if pid <= 0 {
		return "", fmt.Errorf("process %d: %w", pid, fs.ErrNotExist)
	}
	var buffer [vnodePathInfoSize]byte
	if _, _, errno := syscall.Syscall6(syscall.SYS_PROC_INFO, procInfoCallPIDInfo, uintptr(pid), procPIDVNODEPathInfo, 0,
		uintptr(unsafe.Pointer(&buffer[0])), uintptr(len(buffer))); errno != 0 {
		return "", errno
	}
	path, _, _ := bytes.Cut(buffer[cdirPathOffset:cdirPathOffset+cdirPathSize], []byte{0})
	if len(path) == 0 {
		return "", errors.New("process working directory unavailable")
	}
	var stat syscall.Stat_t
	if err := syscall.Stat(string(path), &stat); err != nil {
		if errors.Is(err, fs.ErrNotExist) || err == syscall.ENOTDIR {
			return "", ErrCWDDeleted
		}
		return "", err
	}
	if stat.Ino != binary.NativeEndian.Uint64(buffer[cdirInoOffset:]) {
		return "", ErrCWDDeleted
	}
	return string(path), nil
}

const (
	procInfoCallPIDInfo = 2  // PROC_INFO_CALL_PIDINFO
	procPIDPathInfo     = 11 // PROC_PIDPATHINFO
	procPIDPathMaxSize  = 4 * 1024
)

// Executable asks the kernel for the process's vnode path, as proc_pidpath does. Unlike
// KERN_PROCARGS2 it resolves symlinks, so it names the binary the process really runs even after
// a package manager repointed the symlink it was started through. It needs no cgo.
func Executable(pid int) (string, error) {
	if pid <= 0 {
		return "", fmt.Errorf("process %d: %w", pid, fs.ErrNotExist)
	}
	buffer := make([]byte, procPIDPathMaxSize)
	if _, _, errno := syscall.Syscall6(syscall.SYS_PROC_INFO, procInfoCallPIDInfo, uintptr(pid), procPIDPathInfo, 0,
		uintptr(unsafe.Pointer(&buffer[0])), uintptr(len(buffer))); errno != 0 {
		return "", errno
	}
	// The raw syscall does not return the length through Go's r1; the path is NUL-terminated.
	path, _, _ := bytes.Cut(buffer, []byte{0})
	if len(path) == 0 {
		return "", errors.New("process executable unavailable")
	}
	return string(path), nil
}
