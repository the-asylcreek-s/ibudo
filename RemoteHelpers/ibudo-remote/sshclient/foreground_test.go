package sshclient

import (
	"errors"
	"testing"

	"ibudo-remote/internal/protocol"
)

func TestDecodeForeground(t *testing.T) {
	t.Parallel()
	frame := func(kind protocol.MessageKind, payload string) Frame {
		return Frame{ProtocolVersion: 1, Channel: ControlChannel, RequestID: "r", Sequence: 1, MessageKind: kind, Payload: []byte(payload)}
	}
	got, err := DecodeForeground(frame(protocol.ResponseKind, `{"status":"ok","foreground":{"pid":7,"ppid":3,"pgid":7,"tty":9,"executable":"/usr/bin/nvim"}}`))
	if err != nil || got.PID != 7 || got.Executable != "/usr/bin/nvim" || got.PGID != 7 {
		t.Fatalf("%+v %v", got, err)
	}
	if got.CWD != "" {
		t.Fatalf("a reply from a helper without the fallback decoded cwd %q", got.CWD)
	}
	withCWD, err := DecodeForeground(frame(protocol.ResponseKind, `{"status":"ok","foreground":{"pid":7,"ppid":3,"pgid":7,"tty":9,"cwd":"/srv/app"}}`))
	if err != nil || withCWD.CWD != "/srv/app" {
		t.Fatalf("%+v %v", withCWD, err)
	}
	var refusal *ForegroundError
	if _, err := DecodeForeground(frame(protocol.ErrorKind, `{"code":"no_anchor"}`)); !errors.As(err, &refusal) || refusal.Code != "no_anchor" {
		t.Fatalf("refusal: %v", err)
	}
	for _, bad := range []Frame{
		frame(protocol.ResponseKind, `{"status":"ok"}`),
		frame(protocol.ResponseKind, `{"status":"ok","foreground":{"pid":0}}`),
		frame(protocol.ErrorKind, `{}`),
		{Channel: RemoteToolChannel, MessageKind: protocol.ResponseKind, Payload: []byte(`{"status":"ok","foreground":{"pid":7}}`)},
	} {
		if _, err := DecodeForeground(bad); !errors.Is(err, ErrProtocol) {
			t.Errorf("%s accepted: %v", bad.Payload, err)
		}
	}
}
