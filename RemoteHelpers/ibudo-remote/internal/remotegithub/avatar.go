package remotegithub

import (
	"errors"
	"net/url"
	"strings"
)

func avatarDestination(host, raw string) (*url.URL, error) {
	u, err := url.Parse(raw)
	if err != nil || !validHost(host) || len(raw) > 4096 || u.Scheme != "https" || u.User != nil || u.Fragment != "" || (u.Port() != "" && u.Port() != "443") {
		return nil, errors.New("invalid_avatar")
	}
	for _, part := range strings.Split(u.Path, "/") {
		if part == "." || part == ".." {
			return nil, errors.New("invalid_avatar")
		}
	}
	allowed := host == "github.com" && u.Hostname() == "avatars.githubusercontent.com"
	if host != "github.com" {
		allowed = u.Hostname() == host && strings.HasPrefix(u.Path, "/avatars/") || strings.HasSuffix(host, ".ghe.com") && u.Hostname() == "avatars."+host
	}
	if !allowed {
		return nil, errors.New("invalid_avatar")
	}
	return u, nil
}
