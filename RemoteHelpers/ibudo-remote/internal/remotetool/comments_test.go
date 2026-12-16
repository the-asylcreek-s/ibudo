package remotetool

import (
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"
)

func commentFixture(t *testing.T) (*Service, Registration, Request) {
	s, register := fixture(t)
	path := "/remote/unsaved.lua"
	register.CurrentFile = &path
	reg, err := s.RegisterOwned(register, nil)
	if err != nil {
		t.Fatal(err)
	}
	return s, reg, Request{Method: CommentMethod, Comment: &Comment{CommentID: "id", Path: path, StartLine: 1, EndLine: 2, SelectedText: "unsaved\nsource", CommentText: "note"}}
}

func TestCommentForwardingOutsideLock(t *testing.T) {
	s, reg, request := commentFixture(t)
	s.SetCommentForwarder(func(r Request) (any, error) { s.Observation(); return nil, errors.New("app_rejected") })
	done := make(chan error, 1)
	go func() { _, err := s.EditorRequest(reg.RegistrationID, request); done <- err }()
	select {
	case err := <-done:
		if err == nil || err.Error() != "app_rejected" {
			t.Fatalf("ack: %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("service held lock across app callback")
	}
	s.SetCommentForwarder(func(Request) (any, error) { return map[string]string{"status": "ok"}, nil })
	if _, err := s.EditorRequest(reg.RegistrationID, request); err != nil {
		t.Fatal(err)
	}
}

func TestCommentRejectsInvalidPathAndBounds(t *testing.T) {
	for name, mutate := range map[string]func(*Request){
		"path":   func(r *Request) { r.Comment.Path = "/remote/not-registered" },
		"range":  func(r *Request) { r.Comment.StartLine = 0 },
		"source": func(r *Request) { r.Comment.SelectedText = strings.Repeat("x", 65541) },
		"text":   func(r *Request) { r.Comment.CommentText = strings.Repeat("x", 8193) },
	} {
		t.Run(name, func(t *testing.T) {
			s, reg, r := commentFixture(t)
			mutate(&r)
			s.SetCommentForwarder(func(Request) (any, error) { t.Fatal("forwarded rejected request"); return nil, nil })
			if _, err := s.EditorRequest(reg.RegistrationID, r); err == nil {
				t.Fatal("accepted")
			}
		})
	}
}

func TestCommentCWDIsAcceptedOnlyOnHelperForward(t *testing.T) {
	_, reg, request := commentFixture(t)
	request.Address, request.RegistrationID, request.CapabilityID, request.RegistrationGeneration = reg.Address, reg.RegistrationID, reg.CapabilityID, reg.RegistrationGeneration
	cwd := "/remote"
	request.CWD = &cwd
	data, err := json.Marshal(request)
	if err != nil {
		t.Fatal(err)
	}
	var decoded Request
	if err := Decode(data, &decoded); err == nil {
		t.Fatal("editor supplied a working directory in a comment")
	}
	if err := DecodeForwardedEditorRequest(data, &decoded); err != nil || decoded.CWD == nil || *decoded.CWD != cwd {
		t.Fatalf("failed to read helper-authored working directory: %v", err)
	}
}

func TestLargeCommentWireLimits(t *testing.T) {
	_, _, r := commentFixture(t)
	r.Comment.SelectedText = strings.Repeat("\x00", 65540)
	data, _ := json.Marshal(r)
	var decoded Request
	if err := Decode(data, &decoded); err != nil {
		t.Fatal(err)
	}
	r.Method = "tool.nvim.open"
	data, _ = json.Marshal(r)
	if Decode(data, &decoded) == nil {
		t.Fatal("large non-comment message accepted")
	}
}
