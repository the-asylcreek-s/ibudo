package portscan

import (
	"encoding/binary"
	"encoding/hex"
	"net/netip"
	"strconv"
	"strings"
)

// procSocket is a listening row of /proc/net/tcp or /proc/net/tcp6.
type procSocket struct {
	port    int
	address netip.Addr
	uid     int
	inode   uint64
}

// parseProcTCPRow reads one row. It reports false for the header and for sockets that do not listen.
func parseProcTCPRow(row string) (procSocket, bool) {
	fields := strings.Fields(row)
	const listening = "0A"
	if len(fields) < 10 || fields[3] != listening {
		return procSocket{}, false
	}
	addressHex, portHex, _ := strings.Cut(fields[1], ":")
	raw, rawErr := hex.DecodeString(addressHex)
	port, portErr := strconv.ParseUint(portHex, 16, 16)
	uid, uidErr := strconv.Atoi(fields[7])
	inode, inodeErr := strconv.ParseUint(fields[9], 10, 64)
	if rawErr != nil || portErr != nil || uidErr != nil || inodeErr != nil || len(raw)%4 != 0 || port == 0 {
		return procSocket{}, false
	}
	// The kernel prints each 32-bit word of the address as a number in its own byte order.
	for word := 0; word < len(raw); word += 4 {
		binary.NativeEndian.PutUint32(raw[word:], binary.BigEndian.Uint32(raw[word:]))
	}
	address, ok := netip.AddrFromSlice(raw)
	return procSocket{port: int(port), address: address, uid: uid, inode: inode}, ok
}
