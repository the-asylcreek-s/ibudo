//go:build !darwin

package main

import "net"

// Native credential assistance is not implemented outside macOS.
func authenticateHostPeer(net.Conn) hostPeerAuthorization { return hostPeerAuthorization{} }

func localPeerPID(*net.UnixConn) int { return 0 }

func localProcessExecutable(int) string { return "" }
