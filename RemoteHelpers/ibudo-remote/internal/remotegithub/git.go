package remotegithub

import (
	"context"
	"encoding/base64"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"

	"ibudo-remote/internal/remotegit"
)

func (s *Service) Git(ctx context.Context, request remotegit.Request, input *os.File, emit func(remotegit.Event) error) remotegit.Result {
	request.Context = request.GitHubContext
	w, ok := s.get(request)
	if !ok {
		return remotegit.Result{ExitCode: 126, Code: "invalid_repository"}
	}
	if request.TimeoutMS < 1 || request.TimeoutMS > 3600000 {
		return remotegit.Result{ExitCode: 126, Code: "invalid_request"}
	}
	ctx, cancel := context.WithTimeout(ctx, time.Duration(request.TimeoutMS)*time.Millisecond)
	defer cancel()
	defer func() {
		if ctx.Err() != nil {
			s.mu.Lock()
			w.cancel()
			if w.timer != nil {
				w.timer.Stop()
			}
			delete(s.contexts, request.Context)
			s.mu.Unlock()
		}
	}()
	// Ending the context does not stop a started command: a workflow also ends when its viewer goes away.
	env := copyEnvironment(w.environment)
	if len(request.Arguments) > 0 && request.Arguments[0] == "fetch" {
		var code string
		env, code = s.fetchEnvironment(ctx, w, request)
		if code != "" {
			return remotegit.Result{ExitCode: 126, Code: "github_" + code}
		}
	}
	request.Snapshot = env
	return s.git.Execute(ctx, request, input, emit)
}
func (s *Service) fetchEnvironment(ctx context.Context, w *workflow, request remotegit.Request) (map[string]string, string) {
	source := ""
	for i, arg := range request.Arguments {
		if arg == "--" && i+1 < len(request.Arguments) {
			source = request.Arguments[i+1]
			break
		}
	}
	if source == "" {
		return nil, "invalidRequest"
	}
	lookup := request
	lookup.Arguments = []string{"ls-remote", "--get-url", "--", source}
	lookup.Snapshot = w.environment
	lookup.StdoutLimit = 16384
	lookup.StderrLimit = 0
	var output strings.Builder
	result := s.git.Execute(ctx, lookup, nil, func(e remotegit.Event) error {
		if e.Kind == "stdout" {
			output.Write(e.Data)
		}
		return nil
	})
	if result.ExitCode != 0 || result.Code != "" || result.StdoutTruncated {
		return nil, "invalidRequest"
	}
	destination := strings.TrimSpace(output.String())
	env := copyEnvironment(w.environment)
	if !strings.HasPrefix(destination, "https://") {
		return env, ""
	}
	parsed, err := url.Parse(destination)
	if err != nil || parsed.Scheme != "https" || parsed.User != nil || parsed.RawQuery != "" || parsed.Fragment != "" || parsed.Port() != "" || !validHost(parsed.Host) {
		return nil, "invalidRequest"
	}
	name := strings.TrimSuffix(strings.TrimPrefix(parsed.Path, "/"), ".git")
	parts := strings.Split(name, "/")
	if len(parts) != 2 || parts[0] == "" || parts[1] == "" {
		return nil, "invalidRequest"
	}
	allowed := false
	for _, repository := range request.GitHubFetchRepositories {
		if repository.Host == parsed.Host && strings.EqualFold(repository.NameWithOwner, name) {
			allowed = true
		}
	}
	if !allowed {
		return nil, "invalidRequest"
	}
	token, code := w.token(ctx, parsed.Host)
	if code != "" {
		return nil, code
	}
	for key := range env {
		if strings.HasPrefix(key, "GIT_TRACE") || key == "GIT_CURL_VERBOSE" {
			delete(env, key)
		}
	}
	count := 0
	if value := env["GIT_CONFIG_COUNT"]; value != "" {
		count, err = strconv.Atoi(value)
		if err != nil || count < 0 || count > 64 {
			return nil, "invalidRequest"
		}
	}
	authorization := base64.StdEncoding.EncodeToString([]byte("x-access-token:" + token))
	settings := [][2]string{{"http." + destination + ".extraHeader", ""}, {"http." + destination + ".extraHeader", "Authorization: Basic " + authorization}, {"http." + destination + ".followRedirects", "false"}, {"credential.helper", ""}}
	for index, setting := range settings {
		env["GIT_CONFIG_KEY_"+strconv.Itoa(count+index)] = setting[0]
		env["GIT_CONFIG_VALUE_"+strconv.Itoa(count+index)] = setting[1]
	}
	env["GIT_CONFIG_COUNT"] = strconv.Itoa(count + len(settings))
	return env, ""
}
