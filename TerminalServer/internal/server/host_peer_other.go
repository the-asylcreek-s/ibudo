//go:build !darwin

package server

import "net"

// Native credential assistance is not implemented outside macOS.
func authenticateHostPeer(net.Conn) hostPeerAuthorization { return hostPeerAuthorization{} }

// selfSignature reports this process's own code signature. team is "" for ad hoc or
// unsigned code. There are no code signatures outside macOS, so nothing is ever unreadable
// and ok is true; the server starts normally.
func selfSignature() (identifier, team, hash string, ok bool) { return "", "", "", true }

func localPeerPID(*net.UnixConn) int { return 0 }

func localProcessExecutable(int) string { return "" }
