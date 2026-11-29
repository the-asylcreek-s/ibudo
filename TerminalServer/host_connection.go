package main

import (
	"bufio"
	"context"
	"encoding/json"
	"net"
	"time"
)

const hostEnvelopeLimit = 2*1024*1024 + 4096
const hostRequestLimit = 64 * 1024
const hostUploadRequestLimit = 2 * 1024 * 1024

func hostRequestSizeLimit(method string) int {
	switch method {
	case "files.upload.append":
		return hostUploadRequestLimit
	case "composer.add":
		return 1 << 20
	default:
		return hostRequestLimit
	}
}

// Service replies bypass viewer queues. Only a fresh connection can enter here.
func (s *server) serveHost(conn net.Conn, scan *bufio.Scanner, req *hostRequest, size int) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	conn.SetDeadline(time.Now().Add(30 * time.Second))
	go func() {
		scan.Scan() // Disconnect or additional input cancels the single request.
		cancel()
	}()
	var response hostResponse
	if req == nil || size > hostRequestSizeLimit(req.Method) {
		response = hostResponse{Version: hostProtocolVersion, Error: &hostServiceError{Code: "invalid_request", Message: "Invalid service envelope."}}
	} else {
		ctx = context.WithValue(ctx, hostPeerKey{}, authenticateHostPeer(conn))
		response = s.host.execute(ctx, *req)
	}
	if ctx.Err() != nil {
		return
	}
	envelope := struct {
		Type    string       `json:"type"`
		Service hostResponse `json:"service"`
	}{"service", response}
	data, err := json.Marshal(envelope)
	if err != nil || len(data) > hostEnvelopeLimit {
		return
	}
	conn.SetWriteDeadline(time.Now().Add(5 * time.Second))
	conn.Write(append(data, '\n'))
}
