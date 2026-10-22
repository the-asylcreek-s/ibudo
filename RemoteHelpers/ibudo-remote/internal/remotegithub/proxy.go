package remotegithub

import (
	"errors"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"golang.org/x/net/http/httpproxy"
)

func repositoryProxy(env map[string]string) func(*http.Request) (*url.URL, error) {
	first := func(upper, lower string) string {
		if env[upper] != "" {
			return env[upper]
		}
		return env[lower]
	}
	value := first("HTTPS_PROXY", "https_proxy")
	if value == "" {
		return func(*http.Request) (*url.URL, error) { return nil, nil }
	}
	proxy, validationError := parseRepositoryProxy(value)
	// httpproxy silently drops malformed proxy URLs. A valid placeholder lets
	// it evaluate only NO_PROXY; the actual proxy is always validated separately.
	useProxy := (&httpproxy.Config{HTTPSProxy: "http://proxy.invalid", NoProxy: first("NO_PROXY", "no_proxy")}).ProxyFunc()
	return func(request *http.Request) (*url.URL, error) {
		selected, err := useProxy(request.URL)
		if err != nil || selected == nil {
			return nil, err
		}
		return proxy, validationError
	}
}

func parseRepositoryProxy(value string) (*url.URL, error) {
	invalid := errors.New("unsupportedNetworkConfiguration")
	if !strings.Contains(value, "://") {
		value = "http://" + value
	}
	proxy, err := url.Parse(value)
	if err != nil || proxy.Hostname() == "" || proxy.Opaque != "" || proxy.ForceQuery || proxy.RawQuery != "" || strings.Contains(value, "#") || (proxy.Path != "" && proxy.Path != "/") {
		return nil, invalid
	}
	switch proxy.Scheme {
	case "http", "https", "socks5", "socks5h":
	default:
		return nil, invalid
	}
	if port := proxy.Port(); port != "" {
		number, err := strconv.ParseUint(port, 10, 16)
		if err != nil || number == 0 {
			return nil, invalid
		}
	}
	return proxy, nil
}
