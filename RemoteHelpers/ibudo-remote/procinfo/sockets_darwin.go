//go:build darwin

package procinfo

import (
	"encoding/binary"
	"errors"
	"fmt"
	"io/fs"
)

// proc_info(2) flavors and struct socket_fdinfo offsets (identical on arm64 and amd64 macOS).
const (
	procInfoCallPIDFDInfo = 3 // PROC_INFO_CALL_PIDFDINFO; 2 silently returns a 136-byte vnode_fdinfo
	procPIDListFDs        = 1 // PROC_PIDLISTFDS
	procPIDFDSocketInfo   = 3 // PROC_PIDFDSOCKETINFO

	fdInfoSize     = 8 // struct proc_fdinfo: int32 fd, uint32 type
	fdTypeSocket   = 2 // PROX_FDTYPE_SOCKET
	socketInfoSize = 792

	sockOptionsOff = 188 // socket_info.soi_options (short)
	sockKindOff    = 256 // socket_info.soi_kind (int32)
	sockUnPathOff  = 282 // socket_info.soi_proto.pri_un.unsi_addr.ua_sun.sun_path
	sockUnPathLen  = 104

	sockKindUnix = 3 // SOCKINFO_UN
	soAcceptConn = 0x2
)

// SocketPaths lists the filesystem paths of the unix sockets pid is listening on.
func SocketPaths(pid int) ([]string, error) {
	if pid <= 0 || pid > 2147483647 {
		return nil, fmt.Errorf("process %d: %w", pid, fs.ErrNotExist)
	}
	var fds []byte
	for attempt := 0; ; attempt++ {
		if attempt == 3 {
			return nil, errors.New("descriptors changed while reading")
		}
		size, err := procInfo(procInfoCallPIDInfo, pid, procPIDListFDs, 0, nil)
		if err != nil {
			return nil, err
		}
		fds = make([]byte, size+16*fdInfoSize)
		n, err := procInfo(procInfoCallPIDInfo, pid, procPIDListFDs, 0, fds)
		if err != nil {
			return nil, err
		}
		if n < len(fds) {
			fds = fds[:n]
			break
		}
	}
	var paths []string
	buffer := make([]byte, socketInfoSize)
	for offset := 0; offset+fdInfoSize <= len(fds); offset += fdInfoSize {
		fd := int32(binary.LittleEndian.Uint32(fds[offset:]))
		if binary.LittleEndian.Uint32(fds[offset+4:]) != fdTypeSocket {
			continue
		}
		n, err := procInfo(procInfoCallPIDFDInfo, pid, procPIDFDSocketInfo, uint64(uint32(fd)), buffer)
		if err != nil || n < socketInfoSize {
			continue // the fd closed between the two calls, or is not readable
		}
		if path, ok := listeningUnixPath(buffer); ok {
			paths = append(paths, path)
		}
	}
	return paths, nil
}

// listeningUnixPath reads one struct socket_fdinfo.
func listeningUnixPath(info []byte) (string, bool) {
	options := binary.LittleEndian.Uint16(info[sockOptionsOff:])
	if binary.LittleEndian.Uint32(info[sockKindOff:]) != sockKindUnix || options&soAcceptConn == 0 {
		return "", false
	}
	raw := info[sockUnPathOff : sockUnPathOff+sockUnPathLen]
	end := 0
	for end < len(raw) && raw[end] != 0 {
		end++
	}
	return string(raw[:end]), end > 0
}
