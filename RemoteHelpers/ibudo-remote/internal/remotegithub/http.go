package remotegithub

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"

	"ibudo-remote/internal/remotegit"
)

func validHost(host string) bool {
	if host == "" || len(host) > 253 || host != strings.ToLower(host) || strings.ContainsAny(host, "/:@?#\\\x00 \r\n\t") {
		return false
	}
	for _, part := range strings.Split(host, ".") {
		if len(part) == 0 || len(part) > 63 || part[0] == '-' || part[len(part)-1] == '-' {
			return false
		}
		for _, c := range part {
			if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
				return false
			}
		}
	}
	return true
}
func destination(host, path string) (*url.URL, error) {
	if !validHost(host) || path == "" || len(path) > 16384 || strings.HasPrefix(path, "/") || strings.ContainsAny(path, "\\#\x00\r\n") {
		return nil, errors.New("invalid_destination")
	}
	relative, err := url.Parse(path)
	if err != nil || relative.IsAbs() || relative.Host != "" || relative.User != nil {
		return nil, errors.New("invalid_destination")
	}
	for _, segment := range strings.Split(relative.Path, "/") {
		if segment == "." || segment == ".." {
			return nil, errors.New("invalid_destination")
		}
	}
	origin := host
	prefix := "/api/v3/"
	if host == "github.com" {
		origin = "api.github.com"
		prefix = "/"
	} else if strings.HasSuffix(host, ".ghe.com") {
		origin = "api." + host
		prefix = "/"
	} else if relative.Path == "graphql" {
		prefix = "/api/"
	}
	return &url.URL{Scheme: "https", Host: origin, Path: prefix + relative.Path, RawPath: prefix + relative.EscapedPath(), RawQuery: relative.RawQuery}, nil
}
func networkTransport(env map[string]string, root string) (*http.Transport, error) {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.Proxy = repositoryProxy(env)
	// Go's Linux trust loader honors these variables. Load a private pool rather
	// than changing process globals or reusing x509's once-cached environment.
	if runtime.GOOS != "darwin" {
		pool := linuxCertificatePool(env, root)
		transport.TLSClientConfig = &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}
	}
	return transport, nil
}

func rootedPath(root, path string) string {
	if filepath.IsAbs(path) {
		return path
	}
	return filepath.Join(root, path)
}
func linuxCertificatePool(env map[string]string, root string) *x509.CertPool {
	pool := x509.NewCertPool()
	files := []string{env["SSL_CERT_FILE"]}
	if files[0] == "" {
		files = []string{"/etc/ssl/certs/ca-certificates.crt", "/etc/pki/tls/certs/ca-bundle.crt", "/etc/ssl/ca-bundle.pem", "/etc/pki/tls/cacert.pem", "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem", "/etc/ssl/cert.pem"}
	}
	for _, path := range files {
		if data, e := os.ReadFile(rootedPath(root, path)); e == nil {
			pool.AppendCertsFromPEM(data)
			break
		}
	}
	dirs := env["SSL_CERT_DIR"]
	if dirs == "" {
		dirs = "/etc/ssl/certs:/etc/pki/tls/certs"
	}
	for _, dir := range strings.Split(dirs, ":") {
		entries, e := os.ReadDir(rootedPath(root, dir))
		if e != nil {
			continue
		}
		for _, entry := range entries {
			data, e := os.ReadFile(filepath.Join(rootedPath(root, dir), entry.Name()))
			if e == nil {
				pool.AppendCertsFromPEM(data)
			}
		}
	}
	return pool
}

// One transport per workflow lets its requests reuse a connection instead of
// paying a TCP and TLS handshake each, about 0.3 s per GitHub request.
func (s *Service) workflowTransport(w *workflow) (*http.Transport, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.transport == nil {
		transport, err := s.transport(w.environment, w.root)
		if err != nil {
			return nil, err
		}
		w.transport = transport
	}
	return w.transport, nil
}

func (w *workflow) closeConnections() {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.closes++
	if w.transport != nil {
		w.transport.CloseIdleConnections()
	}
}

func (s *Service) http(ctx context.Context, w *workflow, request remotegit.Request, input *os.File, emit func(remotegit.Event) error) remotegit.Result {
	var body io.ReadSeeker
	if input != nil {
		body = input
	}
	return s.sendHTTP(ctx, w, request, body, emit)
}

func (s *Service) sendHTTP(ctx context.Context, w *workflow, request remotegit.Request, input io.ReadSeeker, emit func(remotegit.Event) error) remotegit.Result {
	destination, err := destination(request.Host, request.Path)
	avatar := request.Method == "github.avatar"
	if avatar {
		destination, err = avatarDestination(request.Host, request.Path)
		if request.HTTPMethod != "GET" || request.Semantics != "read" || request.InputBytes != 0 {
			return failure("invalidRequest")
		}
	}
	if err != nil {
		return failure("invalidRequest")
	}
	switch request.HTTPMethod {
	case "GET", "POST", "PUT", "PATCH", "DELETE":
	default:
		return failure("invalidRequest")
	}
	if request.Semantics != "read" && request.Semantics != "mutation" || request.InputBytes < 0 || request.InputBytes > 1024*1024 || request.ResponseLimit < 1 || request.ResponseLimit > 16*1024*1024 {
		return failure("invalidRequest")
	}
	if request.InputBytes > 0 && input == nil {
		return failure("invalidRequest")
	}
	transport, err := s.workflowTransport(w)
	if err != nil {
		return failure("unsupportedNetworkConfiguration")
	}
	if transport.Proxy != nil {
		if _, err := transport.Proxy(&http.Request{URL: destination}); err != nil {
			return failure("unsupportedNetworkConfiguration")
		}
	}
	var token string
	if !avatar {
		var code string
		token, code = w.token(ctx, request.Host)
		if code != "" {
			if code == "authenticationRequired" || code == "credentialExecutableMissing" {
				s.invalidate(w)
			}
			return failure(code)
		}
	}
	var body io.Reader
	if input != nil {
		body = io.LimitReader(input, request.InputBytes)
	}
	httpRequest, err := http.NewRequestWithContext(ctx, request.HTTPMethod, destination.String(), body)
	if err != nil {
		return failure("invalidRequest")
	}
	if !avatar {
		httpRequest.Header.Set("Authorization", "Bearer "+token)
	}
	httpRequest.Header.Set("Accept", "application/vnd.github+json")
	httpRequest.Header.Set("X-GitHub-Api-Version", "2022-11-28")
	httpRequest.Header.Set("User-Agent", "Ibudo")
	if request.InputBytes > 0 {
		httpRequest.Header.Set("Content-Type", "application/json")
		httpRequest.ContentLength = request.InputBytes
	}
	if ctx.Err() != nil {
		return failure(contextFailure(ctx))
	}
	client := &http.Client{Transport: transport, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	// One dispatch only. In particular mutation bodies have no GetBody replay path.
	response, err := doHTTP(ctx, client, httpRequest, input, request.Semantics)
	if err != nil {
		code := "transport"
		if ctx.Err() != nil {
			code = contextFailure(ctx)
		}
		return remotegit.Result{Outcome: "uncertain", Failure: code}
	}
	defer response.Body.Close()
	headers := map[string]string{}
	for _, key := range []string{"Link", "Retry-After", "X-RateLimit-Limit", "X-RateLimit-Remaining", "X-RateLimit-Reset", "X-GitHub-Request-Id"} {
		if value := response.Header.Get(key); value != "" && len(value) <= 8192 {
			headers[strings.ToLower(key)] = value
		}
	}
	result := remotegit.Result{StatusCode: response.StatusCode, Headers: headers, Outcome: "responseReceived"}
	if response.StatusCode == 401 {
		s.invalidate(w)
	}
	if response.StatusCode >= 300 && response.StatusCode < 400 {
		result.Failure = "redirectRefused"
		return result
	}
	// Buffer bounded output until complete, so errors cannot masquerade as valid JSON.
	data, err := io.ReadAll(io.LimitReader(response.Body, request.ResponseLimit+1))
	if err != nil {
		result.Failure = "transport"
		if ctx.Err() != nil {
			result.Failure = contextFailure(ctx)
		}
		return result
	}
	if int64(len(data)) > request.ResponseLimit {
		result.Failure = "responseTooLarge"
		return result
	}
	for len(data) > 0 {
		n := min(len(data), remotegit.ChunkBytes)
		if err = emit(remotegit.Event{Kind: "body", Data: data[:n]}); err != nil {
			result.Failure = "transport"
			return result
		}
		data = data[n:]
	}
	return result
}

// Only declared reads may retry. Credential rejection and redirects are final.
func doHTTP(ctx context.Context, client *http.Client, request *http.Request, input io.ReadSeeker, semantics string) (*http.Response, error) {
	for attempt := 0; ; attempt++ {
		response, err := client.Do(request)
		if err != nil || semantics != "read" || attempt >= 2 {
			return response, err
		}
		retry := response.StatusCode == 429 || response.StatusCode == 502 || response.StatusCode == 503 || response.StatusCode == 504 || response.StatusCode == 403 && response.Header.Get("X-RateLimit-Remaining") == "0"
		if !retry {
			return response, nil
		}
		delay := time.Duration(attempt+1) * time.Second
		if value := response.Header.Get("Retry-After"); value != "" {
			if seconds, e := strconv.ParseInt(value, 10, 64); e == nil && seconds >= 0 && seconds <= 3600 {
				delay = time.Duration(seconds) * time.Second
			} else if date, e := http.ParseTime(value); e == nil {
				delay = time.Until(date)
			}
		} else if response.Header.Get("X-RateLimit-Remaining") == "0" {
			if seconds, e := strconv.ParseInt(response.Header.Get("X-RateLimit-Reset"), 10, 64); e == nil {
				delay = time.Until(time.Unix(seconds, 0))
			}
		}
		if delay < 0 {
			delay = 0
		}
		if deadline, ok := ctx.Deadline(); !ok || time.Until(deadline) <= delay {
			return response, nil
		}
		_ = response.Body.Close()
		timer := time.NewTimer(delay)
		select {
		case <-ctx.Done():
			timer.Stop()
			return nil, ctx.Err()
		case <-timer.C:
		}
		next := request.Clone(ctx)
		if input != nil {
			if _, err := input.Seek(0, io.SeekStart); err != nil {
				return nil, err
			}
			next.Body = io.NopCloser(io.LimitReader(input, request.ContentLength))
		}
		request = next
	}
}
