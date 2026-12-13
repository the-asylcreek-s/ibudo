package remotegithub

import (
	"context"
	"encoding/json"
	"ibudo-remote/internal/remotegit"
	"io"
	"net/http"
	"strings"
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

func TestReadAvatarAndCommitAvatars(t *testing.T) {
	t.Parallel()
	s, binding, _ := readFixture(t)
	oid := strings.Repeat("a", 40)
	avatarURL := "https://avatars.githubusercontent.com/u/7?s=64"
	s.transport = func(map[string]string, string) (*http.Transport, error) {
		transport := &http.Transport{}
		transport.RegisterProtocol("https", recordingGitHub(func(r *http.Request) (*http.Response, error) {
			if r.Host == "avatars.githubusercontent.com" {
				if r.Header.Get("Authorization") != "" {
					t.Error("avatar leaked authorization header")
				}
				return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader("png-bytes"))}, nil
			}
			body := `{"data":{"repository":{"nameWithOwner":"test/base","c0":{"author":{"avatarUrl":"` + avatarURL + `"}}}}}`
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body))}, nil
		}))
		return transport, nil
	}
	base := ReadRequest{Root: binding.Root, Repository: binding.Repository}
	// Invalid avatar URLs are refused without making a network request.
	bad := base
	bad.AvatarURL = "https://evil.test/u/7"
	if _, code := s.Read(context.Background(), "github.pr.avatar", bad); code != "invalid_request" {
		t.Fatalf("expected invalid_request for non-allowlisted avatar, got %q", code)
	}
	// Valid avatar URL returns image bytes.
	req := base
	req.AvatarURL = avatarURL
	res, code := s.Read(context.Background(), "github.pr.avatar", req)
	if code != "" {
		t.Fatalf("avatar read failed: %s", code)
	}
	var payload struct {
		Body []byte `json:"body"`
	}
	if err := json.Unmarshal(res.Data, &payload); err != nil || string(payload.Body) != "png-bytes" {
		t.Fatalf("unexpected avatar payload: %v %q", err, string(payload.Body))
	}
	// Invalid commit OID rejected.
	badCommits := base
	badCommits.Commits = []string{"not-a-sha"}
	if _, code := s.Read(context.Background(), "github.pr.commitAvatars", badCommits); code != "invalid_request" {
		t.Fatalf("expected invalid_request for bad commit oid, got %q", code)
	}
	// Valid commit OIDs resolve avatar URLs.
	commitReq := base
	commitReq.Commits = []string{oid}
	commitRes, code := s.Read(context.Background(), "github.pr.commitAvatars", commitReq)
	if code != "" || !strings.Contains(string(commitRes.Data), avatarURL) {
		t.Fatalf("commitAvatars failed: code=%q data=%s", code, string(commitRes.Data))
	}
}
