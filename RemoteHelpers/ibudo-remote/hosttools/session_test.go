package hosttools

import (
	"errors"
	"path/filepath"
	"slices"
	"testing"

	"ibudo-remote/internal/remotetool"
)

func TestStartInstallsCommentForwarder(t *testing.T) {
	home := t.TempDir()
	if err := remotetool.PrepareOwnerToolRoot(home, false); err != nil {
		t.Fatal(err)
	}
	rejection := errors.New("owner_rejected")
	var owner *Session
	var received Request
	session, err := Start(home, "/helper", false, Discovery{Nvim: true, Tmux: true}, "pane", "epoch", func(s *Session, request Request) (any, error) {
		owner, received = s, request
		return nil, rejection
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(session.Close)
	if !slices.Contains(session.Environment(), "IBUDO_REMOTE_TOOL_COMMENTS=1") {
		t.Fatal("enabled host comment ingress was not advertised")
	}
	path := filepath.Join(home, "file")
	register := Request{Method: "tool.register", ProcessID: 1, RPCPath: filepath.Join(home, "nvim.sock"),
		CWD: &home, CurrentFile: &path,
		Address: remotetool.Address{SessionAddress: session.Snapshot().Address,
			ToolKind: "nvim", ToolInstanceID: "nvim", ToolGeneration: 1}}
	result, err := session.service.Apply(register)
	if err != nil {
		t.Fatal(err)
	}
	registration := result.(Registration)
	comment := Comment{CommentID: "original", Path: path, StartLine: 1, EndLine: 1, CommentText: "note"}
	_, err = session.service.Apply(Request{Method: remotetool.CommentMethod, Address: registration.Address,
		RegistrationID: registration.RegistrationID, RegistrationGeneration: registration.RegistrationGeneration,
		CapabilityID: registration.CapabilityID, Sequence: 1, Comment: &comment})
	if !errors.Is(err, rejection) || owner != session || received.Comment != &comment ||
		received.CWD == nil || *received.CWD != home {
		t.Fatalf("forwarded request = %+v, err = %v", received, err)
	}
}
