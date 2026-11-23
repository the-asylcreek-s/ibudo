package main

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"net"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

const (
	remoteProbeDeadline     = 5 * time.Second
	remoteProbeFrameLimit   = 64 * 1024
	remoteProbeUnavailable  = "probe_unavailable"
	remoteProbeEpochChanged = "probe_epoch_changed"
)

func probeRemoteServer(ctx context.Context, socket string) (remoteServerProbe, string) {
	ctx, cancel := context.WithTimeout(ctx, remoteProbeDeadline)
	defer cancel()

	var hello struct {
		Type            string
		ServerID        string
		ProtocolVersion *int
		Build           string
	}
	code := remoteServerExchange(ctx, socket, "{\"op\":\"hello\"}\n", &hello)
	if code != "" {
		return remoteServerProbe{}, code
	}
	if hello.Type != "hello" || !validRemoteServerIdentity(hello.ServerID) || hello.ProtocolVersion == nil ||
		!validRemoteText(hello.Build, 128) {
		return remoteServerProbe{}, "ssh_failed"
	}
	if *hello.ProtocolVersion != protocolVersion {
		return remoteServerProbe{}, "version_mismatch"
	}

	var reply struct {
		Type    string
		Service hostResponse
	}
	code = remoteServerExchange(ctx, socket, "{\"op\":\"service\",\"service\":{\"version\":1,\"id\":\"remote-probe\",\"method\":\"server.info\",\"payload\":{}}}\n", &reply)
	if code != "" {
		return remoteServerProbe{}, code
	}
	response := reply.Service
	if reply.Type != "service" || response.Version != hostProtocolVersion || response.ID != "remote-probe" ||
		response.Error != nil || !validRemoteServerIdentity(response.Identity.ServerID) || !validRemoteServerIdentity(response.Identity.Epoch) {
		return remoteServerProbe{}, "ssh_failed"
	}
	var info struct {
		Hostname       string
		OS             string
		Methods        []string
		DirectOwnerGUI *bool
	}
	if json.Unmarshal(response.Result, &info) != nil || info.OS != "darwin" || info.Hostname == "" ||
		!validRemoteText(info.Hostname, 255) || !slices.Contains(info.Methods, "server.info") ||
		info.DirectOwnerGUI == nil || *info.DirectOwnerGUI {
		return remoteServerProbe{}, "ssh_failed"
	}
	if response.Identity.Epoch != hello.ServerID {
		return remoteServerProbe{}, remoteProbeEpochChanged
	}
	return remoteServerProbe{
		remoteServerVersion{info.Hostname, *hello.ProtocolVersion, hello.Build},
		response.Identity.ServerID,
		response.Identity.Epoch,
	}, ""
}

func remoteServerExchange(ctx context.Context, socket, request string, reply any) string {
	dialer := net.Dialer{}
	conn, err := dialer.DialContext(ctx, "unix", socket)
	if err != nil {
		return remoteProbeUnavailable
	}
	defer conn.Close()
	stop := context.AfterFunc(ctx, func() { _ = conn.Close() })
	defer stop()
	if deadline, ok := ctx.Deadline(); ok {
		_ = conn.SetDeadline(deadline)
	}
	if _, err := io.WriteString(conn, request); err != nil {
		return remoteProbeUnavailable
	}
	frame, err := bufio.NewReaderSize(conn, remoteProbeFrameLimit).ReadSlice('\n')
	if err != nil {
		if err == bufio.ErrBufferFull || len(frame) != 0 {
			return "ssh_failed"
		}
		return remoteProbeUnavailable
	}
	if json.Unmarshal(frame, reply) != nil {
		return "ssh_failed"
	}
	return ""
}

func validRemoteText(value string, limit int) bool {
	return len(value) <= limit && utf8.ValidString(value) && !strings.ContainsFunc(value, unicode.IsControl)
}
