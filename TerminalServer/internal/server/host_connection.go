package server

import (
	"bufio"
	"context"
	"encoding/json"
	"net"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

// Service replies bypass viewer queues. Only a fresh connection can enter here.
func (s *server) serveHost(conn net.Conn, scan *bufio.Scanner, req *hostapi.Request, size int) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	conn.SetDeadline(time.Now().Add(30 * time.Second))
	go func() {
		scan.Scan() // Disconnect or additional input cancels the single request.
		cancel()
	}()
	var response hostapi.Response
	if req == nil || size > hostapi.RequestSizeLimit(req.Method) {
		response = hostapi.Response{Version: hostapi.Version, Error: &hostapi.Error{Code: "invalid_request", Message: "Invalid service envelope."}}
	} else {
		ctx = context.WithValue(ctx, hostPeerKey{}, authenticateHostPeer(conn))
		response = s.host.execute(ctx, *req)
	}
	if ctx.Err() != nil {
		return
	}
	envelope := struct {
		Type    string           `json:"type"`
		Service hostapi.Response `json:"service"`
	}{"service", response}
	data, err := json.Marshal(envelope)
	if err != nil || len(data) > hostapi.EnvelopeLimit {
		return
	}
	conn.SetWriteDeadline(time.Now().Add(5 * time.Second))
	conn.Write(append(data, '\n'))
}
