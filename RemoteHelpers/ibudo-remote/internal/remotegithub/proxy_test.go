package remotegithub

import (
	"context"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync/atomic"
	"testing"
)

func TestMalformedProxyFailsClosedAndRedactsSettings(t *testing.T) {
	t.Parallel()
	for _, value := range []string{"http://%", "http://", "http://proxy:bad", "http://proxy:0", "http://proxy:65536", "ftp://proxy", "http://proxy/path", "http://proxy?private", "http://proxy#private", "http://user:private%ZZ@proxy"} {
		t.Run(value, func(t *testing.T) {
			transport, err := networkTransport(map[string]string{"HTTPS_PROXY": value, "https_proxy": "http://fallback.example:8080"}, t.TempDir())
			if err != nil {
				t.Fatal(err)
			}
			target, _ := url.Parse("https://api.github.com/user")
			proxy, err := transport.Proxy(&http.Request{URL: target})
			if proxy != nil || err == nil || err.Error() != "unsupportedNetworkConfiguration" {
				t.Fatal("malformed active proxy must return only a redacted error")
			}
		})
	}
}

func TestMalformedProxyPreservesDestinationBypass(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		host, rule string
		bypass     bool
	}{
		{"api.github.com", "api.github.com", true}, {"api.github.com", "github.com", true},
		{"api.github.com", ".github.com", true}, {"api.github.com", "*.github.com", true},
		{"api.github.com", "api.github.com:443", true}, {"api.github.com", "api.github.com:80", false},
		{"api.github.com", "*", true}, {"api.github.com", ".api.github.com", false},
		{"api.github.com", "other.example", false}, {"api.github.com", "github.com.evil", false},
		{"10.1.2.3", "10.0.0.0/8", true}, {"11.1.2.3", "10.0.0.0/8", false},
		{"[2001:db8::1]", "2001:db8::/32", true}, {"[2001:db9::1]", "2001:db8::/32", false},
		{"localhost", "", true}, {"127.0.0.1", "", true}, {"[::1]", "", true},
	} {
		transport, err := networkTransport(map[string]string{"HTTPS_PROXY": "http://%", "no_proxy": tc.rule}, t.TempDir())
		if err != nil {
			t.Fatal(err)
		}
		target, _ := url.Parse("https://" + tc.host + "/user")
		proxy, err := transport.Proxy(&http.Request{URL: target})
		if proxy != nil || (err == nil) != tc.bypass {
			t.Errorf("host=%s bypass=%t error=%v", tc.host, tc.bypass, err)
		}
	}
}

func TestProxySchemesCredentialsAndEnvironmentPrecedence(t *testing.T) {
	t.Parallel()
	target, _ := url.Parse("https://api.github.com/user")
	for _, scheme := range []string{"http", "https", "socks5", "socks5h"} {
		transport, _ := networkTransport(map[string]string{"https_proxy": scheme + "://user%40name:p%3Ass@proxy.example:8080"}, t.TempDir())
		proxy, err := transport.Proxy(&http.Request{URL: target})
		if err != nil || proxy == nil {
			t.Fatal("valid proxy rejected")
		}
		password, _ := proxy.User.Password()
		if proxy.Scheme != scheme || proxy.Host != "proxy.example:8080" || proxy.User.Username() != "user@name" || password != "p:ss" {
			t.Fatal("proxy parsing changed")
		}
	}
	for _, env := range []map[string]string{
		{"HTTPS_PROXY": "", "https_proxy": "proxy.example:8080"},
		{"HTTPS_PROXY": "proxy.example:8080", "https_proxy": "http://other.example", "NO_PROXY": "other.example", "no_proxy": "*"},
	} {
		transport, _ := networkTransport(env, t.TempDir())
		proxy, err := transport.Proxy(&http.Request{URL: target})
		if err != nil || proxy == nil || proxy.Host != "proxy.example:8080" {
			t.Fatal("proxy precedence changed")
		}
	}
	transport, _ := networkTransport(map[string]string{"HTTP_PROXY": "http://%", "ALL_PROXY": "http://%"}, t.TempDir())
	if proxy, err := transport.Proxy(&http.Request{URL: target}); proxy != nil || err != nil {
		t.Fatal("unrelated proxy selected")
	}
}

func TestInvalidProxyPreflightPreventsDialAndPreservesExplicitBypass(t *testing.T) {
	t.Parallel()
	var calls, dials atomic.Int32
	service, request := httpFixture(t, func(w http.ResponseWriter, r *http.Request) { calls.Add(1); w.WriteHeader(200) })
	w, _ := service.get(request)
	w.environment["HTTPS_PROXY"] = "http://%"
	fixtureTransport := service.transport
	service.transport = func(env map[string]string, root string) (*http.Transport, error) {
		transport, err := networkTransport(env, root)
		if err != nil {
			return nil, err
		}
		fixture, err := fixtureTransport(env, root)
		if err != nil {
			return nil, err
		}
		transport.TLSClientConfig = fixture.TLSClientConfig
		transport.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
			dials.Add(1)
			return fixture.DialContext(ctx, network, address)
		}
		return transport, nil
	}
	for _, semantics := range []string{"read", "mutation"} {
		request.Semantics = semantics
		result := execute(service, request)
		if result.Failure != "unsupportedNetworkConfiguration" || result.Outcome != "notDispatched" || calls.Load() != 0 || dials.Load() != 0 {
			t.Fatal(result, calls.Load(), dials.Load())
		}
	}
	// A workflow's environment is fixed in production, so its transport is built once.
	// Each environment change here starts a new transport.
	w.environment["NO_PROXY"] = "api.github.com:443"
	w.transport = nil
	if result := execute(service, request); result.StatusCode != 200 || result.Failure != "" || calls.Load() != 1 {
		t.Fatal(result, calls.Load())
	}
	delete(w.environment, "NO_PROXY")
	w.transport = nil
	for key := range w.environment {
		if strings.Contains(key, "TOKEN") {
			delete(w.environment, key)
		}
	}
	w.tokens = map[string]string{}
	w.environment["PATH"] = "/missing"
	if result := execute(service, request); result.Failure != "unsupportedNetworkConfiguration" || dials.Load() != 1 {
		t.Fatal(result, dials.Load())
	}
}
