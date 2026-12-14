package sshclient

import (
	"bytes"
	"testing"

	"ibudo-remote/internal/protocol"
)

// A read response is the common large frame: a JSON payload carried base64-encoded.
func BenchmarkRemoteFrameDecode(b *testing.B) {
	payload := bytes.Repeat([]byte(`{"offset":0,"data":"QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVo="}`), 6000)
	line, err := protocol.EncodeFrameLine(Frame{ProtocolVersion: 1, Channel: FilesystemChannel, RequestID: "request", Sequence: 1, MessageKind: protocol.ResponseKind, Payload: payload})
	if err != nil {
		b.Fatal(err)
	}
	b.SetBytes(int64(len(line)))
	b.ReportAllocs()
	for b.Loop() {
		if _, err := decodeFrame(line, Filesystem); err != nil {
			b.Fatal(err)
		}
	}
}
