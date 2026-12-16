package remotetool

import "testing"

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

func TestEditorRequestFillsIdentityAndAdvancesSequence(t *testing.T) {
	t.Parallel()
	s, reg, forwarded := ownedEditorFixture(t)
	if _, err := s.EditorRequest(reg.RegistrationID, commentOn("/remote/a.lua")); err != nil {
		t.Fatal(err)
	}
	if forwarded.Address != reg.Address || forwarded.RegistrationID != reg.RegistrationID || forwarded.CapabilityID != reg.CapabilityID || forwarded.RegistrationGeneration != reg.RegistrationGeneration || forwarded.Sequence != 1 {
		t.Fatalf("forwarded identity %+v", forwarded)
	}
	if forwarded.CWD == nil || *forwarded.CWD != "/remote" {
		t.Fatalf("forwarded cwd %v", forwarded.CWD)
	}
	if _, err := s.EditorRequest(reg.RegistrationID, Request{Method: OpenInIbudoMethod, AbsoluteRemotePath: "/remote/b.lua"}); err != nil {
		t.Fatal(err)
	}
	if forwarded.Sequence != 2 || forwarded.AbsoluteRemotePath != "/remote/b.lua" {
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
			if forwarded.Sequence != 0 {
				t.Fatal("forwarded a rejected request")
			}
			if _, err := s.EditorRequest(reg.RegistrationID, commentOn("/remote/a.lua")); err != nil || forwarded.Sequence != 1 {
				t.Fatalf("rejection consumed the sequence: %v, %+v", err, forwarded)
			}
		})
	}
}

func TestEditorRequestRefusesPluginAndUnknownEntries(t *testing.T) {
	t.Parallel()
	s, base := fixture(t)
	file := "/remote/a.lua"
	base.CurrentFile = &file
	v, err := s.Apply(base) // a plugin registration, not owned
	if err != nil {
		t.Fatal(err)
	}
	s.SetCommentForwarder(func(Request) (any, error) { t.Fatal("forwarded"); return nil, nil })
	for _, id := range []string{v.(Registration).RegistrationID, "missing"} {
		if _, err := s.EditorRequest(id, commentOn(file)); err == nil || err.Error() != "stale_tool_identity" {
			t.Fatalf("%s: %v, want stale_tool_identity", id, err)
		}
	}
}
