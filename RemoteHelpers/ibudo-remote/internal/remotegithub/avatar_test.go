package remotegithub

import (
	"context"
	"ibudo-remote/internal/remotegit"
	"io"
	"net/http"
	"testing"
)

func TestAvatarDestinations(t *testing.T) {
	t.Parallel()
	for _, raw := range []string{"http://avatars.githubusercontent.com/u/1", "https://evil.test/u/1", "https://avatars.githubusercontent.com:444/u/1", "https://token@avatars.githubusercontent.com/u/1", "https://avatars.githubusercontent.com/u/../1"} {
		if _, err := avatarDestination("github.com", raw); err == nil {
			t.Fatal("accepted", raw)
		}
	}
	if _, err := avatarDestination("github.com", "https://avatars.githubusercontent.com/u/1?s=64"); err != nil {
		t.Fatal(err)
	}
	if _, err := avatarDestination("git.example.test", "https://git.example.test/avatars/u/1"); err != nil {
		t.Fatal(err)
	}
}
func TestAvatarHasNoAuthorizationAndUsesBoundTransport(t *testing.T) {
	t.Parallel()
	service, request := httpFixture(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "" {
			t.Error("avatar leaked API credentials")
		}
		if r.Host != "avatars.githubusercontent.com" {
			t.Error("wrong destination", r.Host)
		}
		_, _ = io.WriteString(w, "image")
	})
	request.Method = "github.avatar"
	request.Path = "https://avatars.githubusercontent.com/u/1?s=64"
	var body []byte
	result := service.Execute(context.Background(), request, nil, func(e remotegit.Event) error { body = append(body, e.Data...); return nil })
	if result.Failure != "" || result.StatusCode != 200 || string(body) != "image" {
		t.Fatal(result, string(body))
	}
	request.HTTPMethod = "POST"
	if execute(service, request).Failure != "invalidRequest" {
		t.Fatal("accepted mutation")
	}
}
