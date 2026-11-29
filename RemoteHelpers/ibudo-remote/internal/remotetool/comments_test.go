package remotetool

import (
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"
)

func commentFixture(t *testing.T) (*Service, Request) {
	s, register := fixture(t)
	path := "/remote/unsaved.lua"
	register.CurrentFile = &path
	value, err := s.Apply(register)
	if err != nil {
		t.Fatal(err)
	}
	r := value.(Registration)
	return s, Request{Method: CommentMethod, Address: r.Address, RegistrationID: r.RegistrationID, RegistrationGeneration: r.RegistrationGeneration, CapabilityID: r.CapabilityID, Sequence: 1, Comment: &Comment{CommentID: "id", Path: path, StartLine: 1, EndLine: 2, SelectedText: "unsaved\nsource", CommentText: "note"}}
}
func TestCommentAdmissionAndAckOutsideLock(t *testing.T) {
	s, request := commentFixture(t)
	s.SetCommentForwarder(func(r Request) (any, error) { s.Current(); return nil, errors.New("app_rejected") })
	done := make(chan error, 1)
	go func() { _, err := s.Apply(request); done <- err }()
	select {
	case err := <-done:
		if err == nil || err.Error() != "app_rejected" {
			t.Fatalf("ack: %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("service held lock across app callback")
	}
	if _, err := s.Apply(request); err == nil {
		t.Fatal("replay accepted")
	}
	request.Sequence++
	s.SetCommentForwarder(func(Request) (any, error) { return map[string]string{"status": "ok"}, nil })
	if _, err := s.Apply(request); err != nil {
		t.Fatal(err)
	}
}
func TestCommentRejectsInvalidOwnershipPathAndBounds(t *testing.T) {
	for name, mutate := range map[string]func(*Request){
		"session":    func(r *Request) { r.Address.RemoteCapabilitySessionID = "other" },
		"capability": func(r *Request) { r.CapabilityID = "other" },
		"generation": func(r *Request) { r.RegistrationGeneration++ },
		"sequence":   func(r *Request) { r.Sequence++ },
		"path":       func(r *Request) { r.Comment.Path = "/remote/not-registered" },
		"range":      func(r *Request) { r.Comment.StartLine = 0 },
		"source":     func(r *Request) { r.Comment.SelectedText = strings.Repeat("x", 65541) },
		"text":       func(r *Request) { r.Comment.CommentText = strings.Repeat("x", 8193) },
	} {
		t.Run(name, func(t *testing.T) {
			s, r := commentFixture(t)
			mutate(&r)
			s.SetCommentForwarder(func(Request) (any, error) { t.Fatal("forwarded rejected request"); return nil, nil })
			if _, err := s.Apply(r); err == nil {
				t.Fatal("accepted")
			}
		})
	}
	s, r := commentFixture(t)
	s.now = func() time.Time { return time.Now().Add(Lifetime) }
	if _, err := s.Apply(r); err == nil {
		t.Fatal("expired registration accepted")
	}
}
func TestCommentCWDIsAcceptedOnlyOnHelperForward(t *testing.T) {
	_, request := commentFixture(t)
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
func TestLargeCommentWireAndLifecycleLimits(t *testing.T) {
	_, r := commentFixture(t)
	r.Comment.SelectedText = strings.Repeat("\x00", 65540)
	data, _ := json.Marshal(r)
	var decoded Request
	if err := Decode(data, &decoded); err != nil {
		t.Fatal(err)
	}
	submission, _ := json.Marshal(Submission{make([]byte, 32), r})
	var decodedSubmission Submission
	if err := Decode(submission, &decodedSubmission); err != nil {
		t.Fatal(err)
	}
	r.Method = "tool.context.update"
	data, _ = json.Marshal(r)
	if Decode(data, &decoded) == nil {
		t.Fatal("large lifecycle accepted")
	}
}
