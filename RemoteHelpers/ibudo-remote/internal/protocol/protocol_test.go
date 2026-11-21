package protocol

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestNormalizePlatform(t *testing.T) {
	tests := []struct{ os, arch, want string }{
		{"linux", "amd64", "linux-amd64"},
		{"linux", "arm64", "linux-arm64"},
		{"darwin", "arm64", "darwin-arm64"},
	}
	for _, test := range tests {
		got, err := NormalizePlatform(test.os, test.arch)
		if err != nil || got != test.want {
			t.Fatalf("NormalizePlatform(%q, %q) = %q, %v", test.os, test.arch, got, err)
		}
	}
	if _, err := NormalizePlatform("darwin", "amd64"); err == nil {
		t.Fatal("unsupported platform accepted")
	}
}

func TestHandshakeMatchesGoldenTranscript(t *testing.T) {
	challenge := bytes.Repeat([]byte{1}, HandshakeBytes)
	secret := bytes.Repeat([]byte{2}, HandshakeBytes)
	client := ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []Capability{Control, RemoteToolIngress}, Challenge: challenge, SessionSecret: secret}
	digest := strings.Repeat("a", 64)
	hello, err := MakeServerHello(client, "linux-amd64", digest, []Capability{Control, RemoteToolIngress})
	if err != nil {
		t.Fatal(err)
	}
	fixture := filepath.Join("..", "..", "testdata", "protocol-v1", "handshake-transcript.json")
	encoded, err := os.ReadFile(fixture)
	if err != nil {
		t.Fatal(err)
	}
	var transcript string
	if err := json.Unmarshal(encoded, &transcript); err != nil {
		t.Fatal(err)
	}
	want := []byte(transcript)
	if got := CanonicalTranscript(client, hello); !bytes.Equal(got, want) {
		t.Fatalf("transcript mismatch\n%q\n%q", got, want)
	}
	wantMAC, _ := hex.DecodeString("aacfc76411f5bbe085bf1b0c67467f930f7d69c2c3ae085077d9a9816df8ede2")
	if !bytes.Equal(hello.ChallengeResponse, wantMAC) {
		t.Fatalf("HMAC mismatch: %x", hello.ChallengeResponse)
	}
	client.SessionSecret = bytes.Repeat([]byte{3}, HandshakeBytes)
	changed, err := MakeServerHello(client, "linux-amd64", digest, []Capability{Control, RemoteToolIngress})
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Equal(changed.ChallengeResponse, wantMAC) {
		t.Fatal("invalid session secret produced accepted HMAC")
	}
}

func TestHelloAndFrameBounds(t *testing.T) {
	valid := ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []Capability{Control}, Challenge: make([]byte, 32), SessionSecret: make([]byte, 32)}
	if err := valid.Validate(); err != nil {
		t.Fatal(err)
	}
	valid.Challenge = make([]byte, 31)
	if err := valid.Validate(); err == nil {
		t.Fatal("short challenge accepted")
	}
	line := append(bytes.Repeat([]byte(" "), MaximumFrameBytes), '\n')
	if _, err := DecodeFrameLine(line, Primary); err == nil {
		t.Fatal("oversized frame accepted")
	}
	frame := Frame{ProtocolVersion: 1, Channel: ControlChannel, RequestID: "r", Sequence: 0, MessageKind: RequestKind, Payload: []byte("{}")}
	encoded, err := EncodeFrameLine(frame)
	if err != nil {
		t.Fatal(err)
	}
	decoded, err := DecodeFrameLine(encoded, Primary)
	if err != nil || decoded.RequestID != "r" {
		t.Fatalf("frame roundtrip: %#v, %v", decoded, err)
	}
	if _, err := DecodeFrameLine(encoded, Filesystem); err == nil {
		t.Fatal("control accepted on filesystem transport")
	}
	trailingValue := append(append([]byte{}, encoded[:len(encoded)-1]...), []byte("{}\n")...)
	if _, err := DecodeFrameLine(trailingValue, Primary); err == nil {
		t.Fatal("trailing JSON value accepted")
	}
	_ = sha256.Sum256(encoded)
}

func TestSharedFrameGoldenRoundTripsCanonically(t *testing.T) {
	path := filepath.Join("..", "..", "testdata", "protocol-v1", "valid-frame.jsonl")
	want, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	frame, err := DecodeFrameLine(want, Primary)
	if err != nil {
		t.Fatal(err)
	}
	got, err := EncodeFrameLine(frame)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, want) {
		t.Fatalf("canonical frame mismatch\n%s\n%s", got, want)
	}
}

func TestSharedHelloFixturesAndRejectedFrame(t *testing.T) {
	root := filepath.Join("..", "..", "testdata", "protocol-v1")
	clientData, err := os.ReadFile(filepath.Join(root, "client-hello.json"))
	if err != nil {
		t.Fatal(err)
	}
	var client ClientHello
	if err := json.Unmarshal(clientData, &client); err != nil {
		t.Fatal(err)
	}
	if err := client.Validate(); err != nil {
		t.Fatal(err)
	}
	serverData, err := os.ReadFile(filepath.Join(root, "server-hello.json"))
	if err != nil {
		t.Fatal(err)
	}
	var server ServerHello
	if err := json.Unmarshal(serverData, &server); err != nil {
		t.Fatal(err)
	}
	transcriptData, err := os.ReadFile(filepath.Join(root, "handshake-transcript.json"))
	if err != nil {
		t.Fatal(err)
	}
	var transcript string
	if err := json.Unmarshal(transcriptData, &transcript); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(CanonicalTranscript(client, server), []byte(transcript)) {
		t.Fatal("hello fixture transcript mismatch")
	}
	rejected, err := os.ReadFile(filepath.Join(root, "rejected-frame.jsonl"))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := DecodeFrameLine(rejected, Primary); err == nil {
		t.Fatal("rejected fixture accepted")
	}
}

func TestTransportStateRejectsDuplicatesGapsAndUnexpectedDirections(t *testing.T) {
	state := NewTransportState(Primary)
	request := Frame{ProtocolVersion: 1, Channel: ControlChannel, RequestID: "health-1", Sequence: 0, MessageKind: RequestKind, Payload: []byte(`{"method":"control.health"}`)}
	if err := state.AcceptClientFrame(request); err != nil {
		t.Fatal(err)
	}
	if err := state.AcceptClientFrame(request); err == nil {
		t.Fatal("duplicate request accepted")
	}
	gap := request
	gap.RequestID = "health-2"
	gap.Sequence = 2
	if err := state.AcceptClientFrame(gap); err == nil {
		t.Fatal("sequence gap accepted")
	}
	event := request
	event.RequestID = "event-1"
	event.MessageKind = EventKind
	if err := state.AcceptClientFrame(event); err == nil {
		t.Fatal("unexpected event accepted")
	}
	response := request
	response.RequestID = "unknown"
	response.Channel = RemoteToolChannel
	response.Sequence = 1
	response.MessageKind = ResponseKind
	if err := state.AcceptClientFrame(response); err == nil {
		t.Fatal("unknown response accepted")
	}
}

func TestTransportStateAcceptsOnlyExactClientCancellation(t *testing.T) {
	state := NewTransportState(Primary)
	request := Frame{ProtocolVersion: 1, Channel: ControlChannel, RequestID: "cancel-me", Sequence: 0, MessageKind: RequestKind, Payload: []byte(`{"method":"control.health"}`)}
	if err := state.AcceptClientFrame(request); err != nil {
		t.Fatal(err)
	}
	invalid := request
	invalid.Sequence = 1
	invalid.MessageKind = CancellationKind
	invalid.Payload = []byte(`{}`)
	if err := state.AcceptClientFrame(invalid); err == nil {
		t.Fatal("cancellation payload accepted")
	}
	valid := invalid
	valid.Payload = nil
	if err := state.AcceptClientFrame(valid); err != nil {
		t.Fatal(err)
	}
	if err := state.AcceptClientFrame(valid); err == nil {
		t.Fatal("duplicate cancellation accepted")
	}
	valid.RequestID = "unknown"
	if err := state.AcceptClientFrame(valid); err == nil {
		t.Fatal("unknown cancellation accepted")
	}
}

func TestTransportStateRoutesPendingRemoteToolAndRejectsPostCancel(t *testing.T) {
	state := NewTransportState(Primary)
	request := Frame{ProtocolVersion: 1, Channel: RemoteToolChannel, RequestID: "tool-1", Sequence: 0, MessageKind: RequestKind, Payload: []byte(`{}`)}
	if err := state.RegisterRemoteToolRequest(request); err != nil {
		t.Fatal(err)
	}
	cancel := request
	cancel.Sequence = 1
	cancel.MessageKind = CancellationKind
	if err := state.AcceptIngressFrame(cancel); err != nil {
		t.Fatal(err)
	}
	response := request
	response.Sequence = 2
	response.MessageKind = ResponseKind
	if err := state.AcceptClientFrame(response); err == nil {
		t.Fatal("post-cancel response accepted")
	}
}

func TestTransportStateBoundsPendingRemoteToolRequests(t *testing.T) {
	state := NewTransportState(Primary)
	for index := 0; index < MaximumOutstandingRequestsPerChannel; index++ {
		frame := Frame{ProtocolVersion: 1, Channel: RemoteToolChannel, RequestID: fmt.Sprintf("tool-%d", index), Sequence: 0, MessageKind: RequestKind, Payload: []byte(`{}`)}
		if err := state.RegisterRemoteToolRequest(frame); err != nil {
			t.Fatalf("request %d: %v", index, err)
		}
	}
	overflow := Frame{ProtocolVersion: 1, Channel: RemoteToolChannel, RequestID: "overflow", Sequence: 0, MessageKind: RequestKind, Payload: []byte(`{}`)}
	if err := state.RegisterRemoteToolRequest(overflow); err == nil {
		t.Fatal("pending request overflow accepted")
	}
}

func TestAbandonedRemoteRequestsFreeSlotsAndLateResponsesAreIsolated(t *testing.T) {
	state := NewTransportState(Primary)
	for index := 0; index < 40; index++ {
		request := Frame{ProtocolVersion: 1, Channel: RemoteToolChannel, RequestID: fmt.Sprintf("abandoned-%d", index), Sequence: 0, MessageKind: RequestKind, Payload: []byte(`{}`)}
		if err := state.RegisterRemoteToolRequest(request); err != nil {
			t.Fatalf("register %d: %v", index, err)
		}
		state.AbandonRemote(request.RequestID)
		late := request
		late.Sequence = 1
		late.MessageKind = ErrorKind
		if err := state.AcceptClientFrame(late); !errors.Is(err, ErrAbandonedResponse) {
			t.Fatalf("late %d: %v", index, err)
		}
	}
	fresh := Frame{ProtocolVersion: 1, Channel: RemoteToolChannel, RequestID: "fresh", Sequence: 0, MessageKind: RequestKind, Payload: []byte(`{}`)}
	if err := state.RegisterRemoteToolRequest(fresh); err != nil {
		t.Fatalf("fresh request rejected: %v", err)
	}
}

func TestAbandonmentTombstonesAreBounded(t *testing.T) {
	state := NewTransportState(Primary)
	for index := 0; index < MaximumAbandonedRequests+10; index++ {
		request := Frame{ProtocolVersion: 1, Channel: RemoteToolChannel, RequestID: fmt.Sprintf("tombstone-%d", index), Sequence: 0, MessageKind: RequestKind, Payload: []byte(`{}`)}
		if err := state.RegisterRemoteToolRequest(request); err != nil {
			t.Fatal(err)
		}
		state.AbandonRemote(request.RequestID)
	}
	if len(state.abandonedRemote) != MaximumAbandonedRequests {
		t.Fatalf("tombstones=%d", len(state.abandonedRemote))
	}
	if len(state.abandonedOrder) != MaximumAbandonedRequests {
		t.Fatalf("tombstone order=%d", len(state.abandonedOrder))
	}
}

func TestGenerationRequestHistoryHasHardCeilingWithoutPermittingReplay(t *testing.T) {
	state := NewTransportState(Filesystem)
	for index := 0; index < MaximumTrackedRequestIDs; index++ {
		request := Frame{ProtocolVersion: 1, Channel: FilesystemChannel, RequestID: fmt.Sprintf("completed-%d", index), Sequence: 0, MessageKind: RequestKind, Payload: []byte(`{}`)}
		if err := state.AcceptClientFrame(request); err != nil {
			t.Fatalf("request %d: %v", index, err)
		}
	}
	replay := Frame{ProtocolVersion: 1, Channel: FilesystemChannel, RequestID: "completed-0", Sequence: 0, MessageKind: RequestKind, Payload: []byte(`{}`)}
	if err := state.AcceptClientFrame(replay); err == nil {
		t.Fatal("replay accepted at history ceiling")
	}
	overflow := Frame{ProtocolVersion: 1, Channel: FilesystemChannel, RequestID: "history-overflow", Sequence: 0, MessageKind: RequestKind, Payload: []byte(`{}`)}
	if err := state.AcceptClientFrame(overflow); err == nil {
		t.Fatal("new request accepted beyond history ceiling")
	}
	if len(state.seen) != MaximumTrackedRequestIDs {
		t.Fatalf("seen=%d", len(state.seen))
	}
}

func TestRemoteHistorySaturationPreservesReservedControlHealthAndShutdown(t *testing.T) {
	state := NewTransportState(Primary)
	for index := 0; index < MaximumRemoteToolTrackedRequestIDs; index++ {
		request := Frame{ProtocolVersion: 1, Channel: RemoteToolChannel, RequestID: fmt.Sprintf("lifecycle-%d", index), Sequence: 0, MessageKind: RequestKind, Payload: []byte(`{}`)}
		if err := state.RegisterRemoteToolRequest(request); err != nil {
			t.Fatalf("request %d: %v", index, err)
		}
		if index%2 == 0 {
			response := request
			response.Sequence = 1
			response.MessageKind = ErrorKind
			if err := state.AcceptClientFrame(response); err != nil {
				t.Fatalf("complete %d: %v", index, err)
			}
		} else if !state.AbandonRemote(request.RequestID) {
			t.Fatalf("abandon %d failed", index)
		}
	}
	overflow := Frame{ProtocolVersion: 1, Channel: RemoteToolChannel, RequestID: "remote-overflow", Sequence: 0, MessageKind: RequestKind, Payload: []byte(`{}`)}
	if err := state.RegisterRemoteToolRequest(overflow); err == nil {
		t.Fatal("remote history overflow accepted")
	}
	crossChannelReplay := Frame{ProtocolVersion: 1, Channel: ControlChannel, RequestID: "lifecycle-0", Sequence: 0, MessageKind: RequestKind, Payload: []byte(`{"method":"control.health"}`)}
	if err := state.AcceptClientFrame(crossChannelReplay); err == nil {
		t.Fatal("cross-channel duplicate accepted")
	}
	for index := 0; index < MaximumControlTrackedRequestIDs; index++ {
		method := "control.configure_remote_cwd"
		if index == MaximumControlTrackedRequestIDs-1 {
			method = "control.shutdown"
		}
		request := Frame{ProtocolVersion: 1, Channel: ControlChannel, RequestID: fmt.Sprintf("control-%d", index), Sequence: 0, MessageKind: RequestKind, Payload: []byte(fmt.Sprintf(`{"method":%q}`, method))}
		if err := state.AcceptClientFrame(request); err != nil {
			t.Fatalf("reserved control %d: %v", index, err)
		}
	}
	controlOverflow := Frame{ProtocolVersion: 1, Channel: ControlChannel, RequestID: "control-overflow", Sequence: 0, MessageKind: RequestKind, Payload: []byte(`{}`)}
	if err := state.AcceptClientFrame(controlOverflow); err == nil {
		t.Fatal("control history overflow accepted")
	}
	health := controlOverflow
	health.Payload = []byte(HealthPayload)
	if err := state.AcceptClientFrame(health); err != nil {
		t.Fatalf("heartbeat rejected at control history ceiling: %v", err)
	}
	if err := state.AcceptClientFrame(health); err == nil {
		t.Fatal("duplicate heartbeat accepted")
	}
	if len(state.seen) != MaximumTrackedRequestIDs {
		t.Fatalf("seen=%d", len(state.seen))
	}
	if len(state.cancelled) > MaximumTrackedRequestIDs {
		t.Fatalf("cancelled=%d", len(state.cancelled))
	}
	if len(state.abandonedRemote) > MaximumAbandonedRequests {
		t.Fatalf("abandoned=%d", len(state.abandonedRemote))
	}
	if len(state.pendingRemote) != 0 {
		t.Fatalf("pending=%d", len(state.pendingRemote))
	}
	if state.historyByChannel[RemoteToolChannel] != MaximumRemoteToolTrackedRequestIDs || state.historyByChannel[ControlChannel] != MaximumControlTrackedRequestIDs {
		t.Fatalf("history=%v", state.historyByChannel)
	}
}

func TestPrimaryHeartbeatsDoNotExhaustControlHistory(t *testing.T) {
	state := NewTransportState(Primary)
	for index := range MaximumControlTrackedRequestIDs + 10 {
		health := Frame{
			ProtocolVersion: ProtocolVersion, Channel: ControlChannel,
			RequestID: fmt.Sprintf("health-%d", index), MessageKind: RequestKind, Payload: []byte(HealthPayload),
		}
		if err := state.AcceptClientFrame(health); err != nil {
			t.Fatal(err)
		}
		if index%2 == 0 {
			cancel := Frame{
				ProtocolVersion: ProtocolVersion, Channel: ControlChannel,
				RequestID: health.RequestID, MessageKind: CancellationKind, Sequence: 1, Payload: []byte{},
			}
			if err := state.AcceptClientFrame(cancel); err != nil {
				t.Fatal(err)
			}
		}
	}
	if len(state.seen) != 0 || state.historyByChannel[ControlChannel] != 0 {
		t.Fatal("heartbeat consumed control history")
	}
}
