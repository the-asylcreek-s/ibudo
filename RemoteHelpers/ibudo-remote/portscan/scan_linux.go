package portscan

import (
	"bufio"
	"context"
	"errors"
	"io/fs"
	"os"
	"slices"
	"strconv"
	"strings"
	"syscall"
)

// scan reads the kernel's TCP tables, which list every user's listeners. Only this user's
// processes can be named.
func scan(parent context.Context) (Result, error) {
	ctx, cancel := context.WithTimeout(parent, scanTimeout)
	defer cancel()
	sockets, err := listeningSockets(ctx)
	if err != nil {
		return Result{}, err
	}
	owners := socketOwners(ctx, sockets)
	// At the deadline the listeners are still worth returning with the names found so far.
	if errors.Is(ctx.Err(), context.Canceled) {
		return Result{}, ctx.Err()
	}
	found := rows{}
	commands := map[int]string{}
	for _, socket := range sockets {
		pid := owners[socket.inode]
		command, known := commands[pid]
		if pid != 0 && !known {
			name, _ := os.ReadFile("/proc/" + strconv.Itoa(pid) + "/comm")
			command = strings.TrimSuffix(string(name), "\n")
			commands[pid] = command
		}
		found.add(socket.port, pid, command, ipAddress(socket.address))
	}
	return found.result(), nil
}

func listeningSockets(ctx context.Context) ([]procSocket, error) {
	var sockets []procSocket
	for _, path := range []string{"/proc/net/tcp", "/proc/net/tcp6"} {
		table, err := os.Open(path)
		// There is no tcp6 table with IPv6 disabled.
		if errors.Is(err, fs.ErrNotExist) && path == "/proc/net/tcp6" {
			continue
		}
		if err != nil {
			return nil, err
		}
		defer table.Close()
		lines := bufio.NewScanner(table)
		for lines.Scan() {
			if ctx.Err() != nil {
				return nil, ctx.Err()
			}
			if socket, ok := parseProcTCPRow(lines.Text()); ok {
				sockets = append(sockets, socket)
			}
		}
		if err := lines.Err(); err != nil {
			return nil, err
		}
	}
	return sockets, nil
}

// socketOwners maps the inodes of this user's sockets to the lowest PID that holds each.
func socketOwners(ctx context.Context, sockets []procSocket) map[uint64]int {
	uid := os.Getuid()
	unnamed := map[uint64]bool{}
	for _, socket := range sockets {
		if socket.uid == uid {
			unnamed[socket.inode] = true
		}
	}
	owners := map[uint64]int{}
	if len(unnamed) == 0 {
		return owners
	}
	entries, err := os.ReadDir("/proc")
	if err != nil {
		return owners
	}
	var pids []int
	for _, entry := range entries {
		if pid, err := strconv.Atoi(entry.Name()); err == nil {
			pids = append(pids, pid)
		}
	}
	slices.Sort(pids)
	for _, pid := range pids {
		if len(unnamed) == 0 || ctx.Err() != nil {
			break
		}
		process := "/proc/" + strconv.Itoa(pid)
		info, err := os.Stat(process)
		if err != nil {
			continue
		}
		if stat, ok := info.Sys().(*syscall.Stat_t); !ok || int(stat.Uid) != uid {
			continue
		}
		descriptors, err := os.ReadDir(process + "/fd")
		if err != nil {
			continue
		}
		for _, descriptor := range descriptors {
			target, err := os.Readlink(process + "/fd/" + descriptor.Name())
			if err != nil {
				continue
			}
			number, ok := strings.CutPrefix(target, "socket:[")
			if !ok {
				continue
			}
			inode, err := strconv.ParseUint(strings.TrimSuffix(number, "]"), 10, 64)
			if err == nil && unnamed[inode] {
				owners[inode] = pid
				delete(unnamed, inode)
			}
		}
	}
	return owners
}
