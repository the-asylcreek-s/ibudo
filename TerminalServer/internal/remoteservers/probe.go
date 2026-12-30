package remoteservers

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/network"
)

const (
	remoteProbeDeadline      = 5 * time.Second
	remoteProbeFrameLimit    = 64 * 1024
	remoteProbeUnavailable   = "probe_unavailable"
	remoteProbeTimedOut      = "probe_timed_out"
	remoteProbeEpochChanged  = "probe_epoch_changed"
	remoteViewerVersionLower = hostapi.ViewerVersionLower
	remoteServerVersionLower = hostapi.RemoteVersionLower
)

func remoteVersionMismatch(viewer, remote int) string {
	switch {
	case viewer < remote:
		return remoteViewerVersionLower
	case remote < viewer:
		return remoteServerVersionLower
	default:
		return ""
	}
}

func probeRemoteServer(ctx context.Context, dial dialFunc) (Probe, string) {
	ctx, cancel := context.WithTimeout(ctx, remoteProbeDeadline)
	defer cancel()

	var hello struct {
		Type                   string
		ServerID               string
		ProtocolVersion        *int
		MinimumProtocolVersion int
		Build                  string
		ServerVersion          string
	}
	code := remoteServerExchange(ctx, dial, "{\"op\":\"hello\"}\n", &hello)
	if code != "" {
		return Probe{}, code
	}
	if hello.Type != "hello" || !validRemoteServerIdentity(hello.ServerID) || hello.ProtocolVersion == nil ||
		!validRemoteText(hello.Build, 128) || !validRemoteText(hello.ServerVersion, 64) {
		return Probe{}, "ssh_failed"
	}
	remoteRange, ok := hostapi.PeerTerminalProtocol(hello.MinimumProtocolVersion, *hello.ProtocolVersion)
	if !ok {
		return Probe{}, "ssh_failed"
	}
	if code := hostapi.TerminalProtocolMismatch(hostapi.LocalTerminalProtocol, remoteRange); code != "" {
		return Probe{}, code
	}

	const requestID = "remote-probe"
	var reply struct {
		Type    string
		Service json.RawMessage
	}
	request := fmt.Sprintf(
		`{"op":"service","service":{"version":%d,"id":%q,"method":"server.info","payload":{}}}`+"\n",
		hostapi.Version, requestID)
	code = remoteServerExchange(ctx, dial, request, &reply)
	if code != "" {
		return Probe{}, code
	}
	var header struct {
		Version *int
		ID      string
	}
	if reply.Type != "service" || json.Unmarshal(reply.Service, &header) != nil ||
		header.ID != requestID || header.Version == nil {
		return Probe{}, "ssh_failed"
	}
	if code := remoteVersionMismatch(hostapi.Version, *header.Version); code != "" {
		return Probe{}, code
	}
	var response hostapi.Response
	if json.Unmarshal(reply.Service, &response) != nil || response.Error != nil ||
		!validRemoteServerIdentity(response.Identity.ServerID) || !validRemoteServerIdentity(response.Identity.Epoch) {
		return Probe{}, "ssh_failed"
	}
	var info struct {
		Network        *hostapi.NetworkInfo
		Hostname       string
		DeviceKind     string
		OS             string
		Methods        []string
		DirectOwnerGUI *bool
	}
	if json.Unmarshal(response.Result, &info) != nil || info.OS != "darwin" || info.Hostname == "" ||
		!validRemoteText(info.Hostname, 255) || !slices.Contains(info.Methods, "server.info") ||
		info.DirectOwnerGUI == nil || *info.DirectOwnerGUI {
		return Probe{}, "ssh_failed"
	}
	if response.Identity.Epoch != hello.ServerID {
		return Probe{}, remoteProbeEpochChanged
	}
	return Probe{
		Version:        Version{info.Hostname, remoteRange.Current, remoteRange.Minimum, hello.Build, hello.ServerVersion, info.DeviceKind},
		InstallationID: response.Identity.ServerID,
		Epoch:          response.Identity.Epoch,
		Network:        info.Network,
	}, ""
}

// requestProvision sends network.provision to the server that pinned describes. The reply is
// empty when it fails.
func requestProvision(ctx context.Context, dial dialFunc, pinned Probe, self network.Peer) network.Provisioned {
	ctx, cancel := context.WithTimeout(ctx, remoteProbeDeadline)
	defer cancel()
	payload, _ := json.Marshal(self)
	request := fmt.Sprintf(
		`{"op":"service","service":{"version":%d,"id":"remote-provision","identity":{"serverID":%q,"epoch":%q},"method":"network.provision","payload":%s}}`+"\n",
		hostapi.Version, pinned.InstallationID, pinned.Epoch, payload)
	var reply struct {
		Service struct{ Result network.Provisioned }
	}
	if remoteServerExchange(ctx, dial, request, &reply) != "" {
		return network.Provisioned{}
	}
	return reply.Service.Result
}

func remoteServerExchange(ctx context.Context, dial dialFunc, request string, reply any) string {
	// A timeout can be a busy link that is still alive. A connection that ended is not.
	unanswered := func(err error) string {
		if ctx.Err() != nil || errors.Is(err, os.ErrDeadlineExceeded) {
			return remoteProbeTimedOut
		}
		return remoteProbeUnavailable
	}
	conn, err := dial(ctx)
	if err != nil {
		// Over the network the dial is the slow part, and can time out on a busy link too.
		return unanswered(err)
	}
	defer conn.Close()
	stop := context.AfterFunc(ctx, func() { _ = conn.Close() })
	defer stop()
	if deadline, ok := ctx.Deadline(); ok {
		_ = conn.SetDeadline(deadline)
	}
	if _, err := io.WriteString(conn, request); err != nil {
		return unanswered(err)
	}
	frame, err := bufio.NewReaderSize(conn, remoteProbeFrameLimit).ReadSlice('\n')
	if err != nil {
		code := unanswered(err)
		if code != remoteProbeTimedOut && (err == bufio.ErrBufferFull || len(frame) != 0) {
			return "ssh_failed"
		}
		return code
	}
	if json.Unmarshal(frame, reply) != nil {
		return "ssh_failed"
	}
	return ""
}

func validRemoteText(value string, limit int) bool {
	return len(value) <= limit && utf8.ValidString(value) && !strings.ContainsFunc(value, unicode.IsControl)
}
