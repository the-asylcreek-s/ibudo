package hosttools

import (
	"errors"
	"path/filepath"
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
	session, err := Start(home, "/helper", false, Discovery{}, "pane", "epoch", func(s *Session, request Request) (any, error) {
		owner, received = s, request
		return nil, rejection
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(session.Close)
	path := filepath.Join(home, "file")
	registration, err := session.service.RegisterOwned(Request{ProcessID: 1, RPCPath: filepath.Join(home, "nvim.sock"),
		CWD: &home, CurrentFile: &path,
		Address: remotetool.Address{SessionAddress: session.Snapshot().Address,
			ToolKind: "nvim", ToolInstanceID: "nvim", ToolGeneration: 1}}, nil)
	if err != nil {
		t.Fatal(err)
	}
	comment := Comment{CommentID: "original", Path: path, StartLine: 1, EndLine: 1, CommentText: "note"}
	_, err = session.service.EditorRequest(registration.RegistrationID, Request{Method: remotetool.CommentMethod, Comment: &comment})
	if !errors.Is(err, rejection) || owner != session || received.Comment != &comment ||
		received.CWD == nil || *received.CWD != home {
		t.Fatalf("forwarded request = %+v, err = %v", received, err)
	}
}
