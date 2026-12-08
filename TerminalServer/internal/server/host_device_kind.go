package server

import (
	"context"
	"encoding/base64"
	"os/exec"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"time"
)

var hostDeviceKind = sync.OnceValue(func() string {
	if runtime.GOOS != "darwin" {
		return "server"
	}

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	output, err := exec.CommandContext(ctx, "/usr/sbin/ioreg", "-ar", "-d1", "-k", "product-name").Output()
	if err != nil {
		return "server"
	}

	// IORegistry reports the name as either a string or NUL-terminated data.
	property := regexp.MustCompile(`<key>product-name</key>\s*(?:<data>([^<]*)</data>|<string>([^<]*)</string>)`)
	if match := property.FindStringSubmatch(string(output)); match != nil {
		if match[2] != "" {
			return deviceKindForProductName(match[2])
		}
		if name, err := base64.StdEncoding.DecodeString(strings.Join(strings.Fields(match[1]), "")); err == nil {
			return deviceKindForProductName(strings.TrimRight(string(name), "\x00"))
		}
	}
	return "server"
})

func deviceKindForProductName(name string) string {
	switch {
	case strings.HasPrefix(name, "MacBook"):
		return "laptop"
	case strings.HasPrefix(name, "iMac"):
		return "desktop"
	case strings.HasPrefix(name, "Mac mini"):
		return "mini"
	case strings.HasPrefix(name, "Mac Studio"):
		return "studio"
	case strings.HasPrefix(name, "Mac Pro"):
		return "pro"
	default:
		return "server"
	}
}
