//go:build !darwin

package main

import "net"

// Native credential assistance is not implemented outside macOS.
func authenticateHostPeer(net.Conn) hostPeerAuthorization { return hostPeerAuthorization{} }
