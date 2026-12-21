package remotegithub

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/pem"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"ibudo-remote/internal/remotegit"
)

func TestDestinationValidationAndEnterpriseMapping(t *testing.T) {
	t.Parallel()
	for host, want := range map[string]string{"github.com": "https://api.github.com/graphql", "company.ghe.com": "https://api.company.ghe.com/graphql", "git.example.com": "https://git.example.com/api/graphql"} {
		result, err := destination(host, "graphql")
		if err != nil || result.String() != want {
			t.Fatal(host, result, err)
		}
	}
	for _, path := range []string{"https://evil.example/a", "//evil.example", "../user", "%2e%2e/user", "a/../user", "user#fragment", "a\\b"} {
		if _, err := destination("github.com", path); err == nil {
			t.Fatal("accepted", path)
		}
	}
	if result, err := destination("git.example.com", "repos/a/b/git/ref/heads/a%2Fb"); err != nil || !strings.Contains(result.String(), "a%2Fb") {
		t.Fatal(result, err)
	}
}
func httpFixture(t *testing.T, handler http.HandlerFunc) (*Service, remotegit.Request) {
	t.Helper()
	server := httptest.NewTLSServer(handler)
	t.Cleanup(server.Close)
	service, request := fixture(t)
	request.Context = execute(service, request).Context
	request.Method = "github.http"
	request.Host = "github.com"
	request.Path = "user"
	request.HTTPMethod = "GET"
	request.Semantics = "read"
	request.ResponseLimit = 1024
	pool := x509.NewCertPool()
	pool.AddCert(server.Certificate())
	service.transport = func(map[string]string, string) (*http.Transport, error) {
		return &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool, ServerName: "example.com"}, DialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
		}}, nil
	}
	return service, request
}
func TestWorkflowRequestsReuseOneConnection(t *testing.T) {
	t.Parallel()
	service, request := httpFixture(t, func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(200) })
	var transports, dials atomic.Int32
	fixtureTransport := service.transport
	service.transport = func(env map[string]string, root string) (*http.Transport, error) {
		transports.Add(1)
		transport, err := fixtureTransport(env, root)
		if err != nil {
			return nil, err
		}
		dial := transport.DialContext
		transport.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
			dials.Add(1)
			return dial(ctx, network, address)
		}
		return transport, nil
	}
	for range 3 {
		if result := execute(service, request); result.StatusCode != 200 {
			t.Fatal(result)
		}
	}
	if transports.Load() != 1 || dials.Load() != 1 {
		t.Fatal(transports.Load(), dials.Load())
	}
}

func TestHTTPAuthenticationBoundsHeadersAndNoFallback(t *testing.T) {
	t.Parallel()
	var calls atomic.Int32
	service, request := httpFixture(t, func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		if r.Header.Get("Authorization") != "Bearer synthetic" {
			t.Error("missing auth")
		}
		w.Header().Set("X-GitHub-Request-Id", "id")
		w.Header().Set("Set-Cookie", "secret-cookie")
		w.WriteHeader(401)
		_, _ = io.WriteString(w, "denied")
	})
	var body strings.Builder
	result := service.Execute(context.Background(), request, nil, func(e remotegit.Event) error {
		if e.Kind != "body" {
			t.Error(e.Kind)
		}
		body.Write(e.Data)
		return nil
	})
	if result.StatusCode != 401 || result.Outcome != "responseReceived" || calls.Load() != 1 || body.String() != "denied" || result.Headers["set-cookie"] != "" || result.Headers["x-github-request-id"] != "id" {
		t.Fatal(result, calls.Load())
	}
	request.ResponseLimit = 2
	result = execute(service, request)
	if result.Failure != "responseTooLarge" {
		t.Fatal(result)
	}
}
func TestHTTPRedirectRefusesMutationReplay(t *testing.T) {
	t.Parallel()
	var calls atomic.Int32
	service, request := httpFixture(t, func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		w.Header().Set("Location", "https://evil.example/token")
		w.WriteHeader(307)
	})
	request.Semantics = "mutation"
	request.HTTPMethod = "POST"
	result := execute(service, request)
	if result.Failure != "redirectRefused" || result.Outcome != "responseReceived" || calls.Load() != 1 {
		t.Fatal(result, calls.Load())
	}
}
func TestHTTPMutationDisconnectIsUncertainAndNeverRetried(t *testing.T) {
	t.Parallel()
	var calls atomic.Int32
	service, request := httpFixture(t, func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		conn, _, _ := w.(http.Hijacker).Hijack()
		_ = conn.Close()
	})
	request.Semantics = "mutation"
	request.HTTPMethod = "POST"
	result := execute(service, request)
	if result.Outcome != "uncertain" || result.Failure != "transport" || calls.Load() != 1 {
		t.Fatal(result, calls.Load())
	}
}
func TestHTTPRejectsUntrustedTLSBeforeAuthorization(t *testing.T) {
	t.Parallel()
	var calls atomic.Int32
	service, request := httpFixture(t, func(w http.ResponseWriter, r *http.Request) { calls.Add(1) })
	original := service.transport
	service.transport = func(env map[string]string, root string) (*http.Transport, error) {
		tr, e := original(env, root)
		tr.TLSClientConfig.RootCAs = x509.NewCertPool()
		return tr, e
	}
	result := execute(service, request)
	if result.Failure != "transport" || calls.Load() != 0 {
		t.Fatal(result, calls.Load())
	}
}
func TestHTTPTimeoutInvalidatesContext(t *testing.T) {
	t.Parallel()
	service, request := httpFixture(t, func(w http.ResponseWriter, r *http.Request) { <-r.Context().Done() })
	request.TimeoutMS = 40
	result := execute(service, request)
	if result.Failure != "timeout" || result.Outcome != "uncertain" {
		t.Fatal(result)
	}
	if _, ok := service.get(request); ok {
		t.Fatal("cancelled context survived")
	}
}
func TestProxyConfigurationIsPrivateAndHonorsBypass(t *testing.T) {
	t.Setenv("HTTPS_PROXY", "http://wrong.example:1234")
	first, err := networkTransport(map[string]string{"HTTPS_PROXY": "http://first.example:1111", "NO_PROXY": "api.github.com,.internal.example,10.0.0.0/8"}, t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	second, err := networkTransport(map[string]string{"https_proxy": "http://second.example:2222"}, t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	for _, host := range []string{"api.github.com", "x.internal.example", "10.1.2.3", "localhost", "127.0.0.1"} {
		u, _ := url.Parse("https://" + host)
		p, e := first.Proxy(&http.Request{URL: u})
		if e != nil || p != nil {
			t.Fatal(host, p, e)
		}
	}
	u, _ := url.Parse("https://other.example")
	p, _ := first.Proxy(&http.Request{URL: u})
	q, _ := second.Proxy(&http.Request{URL: u})
	if p.Host != "first.example:1111" || q.Host != "second.example:2222" || os.Getenv("HTTPS_PROXY") != "http://wrong.example:1234" {
		t.Fatal(p, q)
	}
}
func TestPrecancelledHTTPDoesNotDispatch(t *testing.T) {
	t.Parallel()
	var calls atomic.Int32
	service, request := httpFixture(t, func(w http.ResponseWriter, r *http.Request) { calls.Add(1) })
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	result := service.Execute(ctx, request, nil, func(remotegit.Event) error { return nil })
	if result.Outcome != "notDispatched" || result.Failure != "cancelled" || calls.Load() != 0 {
		t.Fatal(result)
	}
}

func TestReadRetriesRateLimitWithoutMutationReplay(t *testing.T) {
	t.Parallel()
	var calls atomic.Int32
	service, request := httpFixture(t, func(w http.ResponseWriter, r *http.Request) {
		n := calls.Add(1)
		if n < 3 {
			w.Header().Set("Retry-After", "0")
			w.WriteHeader(429)
		} else {
			_, _ = io.WriteString(w, "ok")
		}
	})
	result := execute(service, request)
	if result.StatusCode != 200 || calls.Load() != 3 {
		t.Fatal(result, calls.Load())
	}
	calls.Store(0)
	request.Semantics = "mutation"
	request.HTTPMethod = "POST"
	result = execute(service, request)
	if result.StatusCode != 429 || calls.Load() != 1 {
		t.Fatal(result, calls.Load())
	}
}
func TestRateLimitBeyondDeadlineReturnsWithoutSleeping(t *testing.T) {
	t.Parallel()
	service, request := httpFixture(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Retry-After", "3600")
		w.WriteHeader(429)
	})
	// The request deadline (seconds) is far shorter than Retry-After, so a client that waited would
	// end in a deadline failure rather than hand back the 429.
	result := execute(service, request)
	if result.StatusCode != 429 || result.Failure != "" {
		t.Fatal(result)
	}
}

func TestRelativeCertificatePathsUseWorkflowRoot(t *testing.T) {
	t.Parallel()
	server := httptest.NewTLSServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
	defer server.Close()
	root := t.TempDir()
	directory := filepath.Join(root, "certificates")
	if err := os.Mkdir(directory, 0700); err != nil {
		t.Fatal(err)
	}
	certificate := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: server.Certificate().Raw})
	if err := os.WriteFile(filepath.Join(root, "custom.pem"), certificate, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(directory, "custom.pem"), certificate, 0600); err != nil {
		t.Fatal(err)
	}
	cwd, _ := os.Getwd()
	if cwd == root {
		t.Fatal("fixture root must differ from helper cwd")
	}
	for _, env := range []map[string]string{{"SSL_CERT_FILE": "custom.pem", "SSL_CERT_DIR": "missing"}, {"SSL_CERT_FILE": "missing", "SSL_CERT_DIR": "certificates"}} {
		pool := linuxCertificatePool(env, root)
		if _, err := server.Certificate().Verify(x509.VerifyOptions{Roots: pool, DNSName: "example.com"}); err != nil {
			t.Fatal("repository-relative trust root not loaded", err)
		}
		wrong := linuxCertificatePool(env, t.TempDir())
		if _, err := server.Certificate().Verify(x509.VerifyOptions{Roots: wrong, DNSName: "example.com"}); err == nil {
			t.Fatal("trust leaked across roots")
		}
	}
}
