package remotetool

import (
	"errors"
	"testing"
)

func TestOpenInIbudoRequiresRegisteredFileAndNextSequence(t *testing.T) {
	service, request := commentFixture(t)
	request.Method, request.AbsoluteRemotePath, request.Comment = OpenInIbudoMethod, request.Comment.Path, nil
	service.SetOpenForwarder(func(received Request) (any, error) {
		if received.AbsoluteRemotePath != request.AbsoluteRemotePath || received.CWD == nil {
			t.Fatalf("forwarded request: %+v", received)
		}
		return nil, errors.New("no Ibudo app is showing this tab")
	})
	wrong := request
	wrong.AbsoluteRemotePath = "/unregistered"
	if _, err := service.Apply(wrong); err == nil || err.Error() != "stale_tool_context" {
		t.Fatal("accepted an unregistered path", err)
	}
	if _, err := service.Apply(request); err == nil || err.Error() != "no Ibudo app is showing this tab" {
		t.Fatal("did not propagate the owner's error", err)
	}
	if _, err := service.Apply(request); err == nil || err.Error() != "stale_tool_identity" {
		t.Fatal("accepted a replay", err)
	}
}
