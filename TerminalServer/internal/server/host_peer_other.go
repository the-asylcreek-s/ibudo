//go:build !darwin

package server

import "net"

// Native credential assistance is not implemented outside macOS.
func authenticateHostPeer(net.Conn) hostPeerAuthorization { return hostPeerAuthorization{} }

// selfSignature reports this process's own code signature. team is "" for ad hoc or
// unsigned code. hash is the code directory hash (kSecCodeInfoUnique), hex encoded,
// and "" when it cannot be read. All three are empty when the running code does not
// match the files on disk.
func selfSignature() (identifier, team, hash string) { return "", "", "" }

func localPeerPID(*net.UnixConn) int { return 0 }

func localProcessExecutable(int) string { return "" }
