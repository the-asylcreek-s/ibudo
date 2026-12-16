package remotetool

import (
	"errors"
	"testing"
)

func ownedEditorFixture(t *testing.T) (*Service, Registration, *Request) {
	t.Helper()
	s, base := fixture(t)
	file := "/remote/a.lua"
	r := nvimRequest(base, "owned", 1, 10)
	r.CurrentFile = &file
	r.Buffers = []string{"/remote/b.lua"}
	reg, err := s.RegisterOwned(r, nil)
	if err != nil {
		t.Fatal(err)
	}
	var forwarded Request
	forward := func(r Request) (any, error) { forwarded = r; return "ok", nil }
	s.SetCommentForwarder(forward)
	s.SetOpenForwarder(forward)
	return s, reg, &forwarded
}

func commentOn(path string) Request {
	return Request{Method: CommentMethod, Comment: &Comment{CommentID: "c", Path: path, StartLine: 1, EndLine: 1, CommentText: "note"}}
}

func TestEditorRequestFillsIdentityFromTheEntry(t *testing.T) {
	t.Parallel()
	s, reg, forwarded := ownedEditorFixture(t)
	if _, err := s.EditorRequest(reg.RegistrationID, commentOn("/remote/a.lua")); err != nil {
		t.Fatal(err)
	}
	if forwarded.Address != reg.Address || forwarded.RegistrationID != reg.RegistrationID || forwarded.CapabilityID != reg.CapabilityID || forwarded.RegistrationGeneration != reg.RegistrationGeneration {
		t.Fatalf("forwarded identity %+v", forwarded)
	}
	if forwarded.CWD == nil || *forwarded.CWD != "/remote" {
		t.Fatalf("forwarded cwd %v", forwarded.CWD)
	}
	if _, err := s.EditorRequest(reg.RegistrationID, Request{Method: OpenInIbudoMethod, AbsoluteRemotePath: "/remote/b.lua"}); err != nil {
		t.Fatal(err)
	}
	if forwarded.Method != OpenInIbudoMethod || forwarded.AbsoluteRemotePath != "/remote/b.lua" {
		t.Fatalf("second request %+v", forwarded)
	}
}

func TestEditorRequestRejections(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct {
		request Request
		want    string
	}{
		"comment path not in buffers": {commentOn("/remote/other.lua"), "stale_tool_context"},
		"open path not in buffers":    {Request{Method: OpenInIbudoMethod, AbsoluteRemotePath: "/remote/other.lua"}, "stale_tool_context"},
		"invalid comment":             {Request{Method: CommentMethod, Comment: &Comment{Path: "/remote/a.lua", StartLine: 1, EndLine: 1, CommentText: "note"}}, "invalid_comment"},
		"invalid path":                {Request{Method: OpenInIbudoMethod, AbsoluteRemotePath: "relative.lua"}, "invalid_remote_path"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			s, reg, forwarded := ownedEditorFixture(t)
			if _, err := s.EditorRequest(reg.RegistrationID, tc.request); err == nil || err.Error() != tc.want {
				t.Fatalf("got %v, want %s", err, tc.want)
			}
			if forwarded.Method != "" {
				t.Fatal("forwarded a rejected request")
			}
			if _, err := s.EditorRequest(reg.RegistrationID, commentOn("/remote/a.lua")); err != nil || forwarded.Method != CommentMethod {
				t.Fatalf("a rejection broke the next request: %v, %+v", err, forwarded)
			}
		})
	}
}

func TestEditorRequestRefusesUnknownEntry(t *testing.T) {
	t.Parallel()
	s, _, _ := ownedEditorFixture(t)
	if _, err := s.EditorRequest("missing", commentOn("/remote/a.lua")); err == nil || err.Error() != "stale_tool_identity" {
		t.Fatalf("got %v, want stale_tool_identity", err)
	}
}

func TestEditorRequestReturnsTheForwardersError(t *testing.T) {
	t.Parallel()
	s, reg, _ := ownedEditorFixture(t)
	s.SetOpenForwarder(func(Request) (any, error) { return nil, errors.New("no Ibudo app is showing this tab") })
	if _, err := s.EditorRequest(reg.RegistrationID, Request{Method: OpenInIbudoMethod, AbsoluteRemotePath: "/remote/a.lua"}); err == nil || err.Error() != "no Ibudo app is showing this tab" {
		t.Fatalf("got %v", err)
	}
}
