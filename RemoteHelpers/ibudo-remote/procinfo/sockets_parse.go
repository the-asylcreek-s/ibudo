package procinfo

import "strings"

const unixListeningFlags = "00010000" // __SO_ACCEPTCON in /proc/net/unix

// listeningUnixPaths returns the filesystem paths of the listening sockets in a /proc/net/unix
// table whose inode is in inodes. Abstract (@) and unnamed sockets are skipped.
func listeningUnixPaths(table string, inodes map[string]bool) []string {
	var paths []string
	for _, line := range strings.Split(table, "\n") {
		// Num RefCount Protocol Flags Type St Inode Path
		fields := strings.Fields(line)
		if len(fields) < 8 || fields[3] != unixListeningFlags || !inodes[fields[6]] {
			continue
		}
		if path := strings.Join(fields[7:], " "); strings.HasPrefix(path, "/") {
			paths = append(paths, path)
		}
	}
	return paths
}
