package server

import (
	"context"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"time"
)

const fallbackUTF8Locale = "en_US.UTF-8"

var appleLocalePattern = regexp.MustCompile(`^[a-z]{2,3}_[A-Z]{2}$`)

var hostUTF8Locale = sync.OnceValue(func() string {
	if runtime.GOOS != "darwin" {
		return fallbackUTF8Locale
	}
	return resolveHostUTF8Locale(readAppleLocale, "/usr/share/locale")
})

func readAppleLocale() string {
	ctx, cancel := context.WithTimeout(context.Background(), 250*time.Millisecond)
	defer cancel()
	output, err := exec.CommandContext(ctx, "/usr/bin/defaults", "read", "-g", "AppleLocale").Output()
	if err != nil {
		return ""
	}
	return string(output)
}

func resolveHostUTF8Locale(readLocale func() string, localeDir string) string {
	identifier, _, _ := strings.Cut(strings.TrimSpace(readLocale()), "@")
	if appleLocalePattern.MatchString(identifier) {
		locale := identifier + ".UTF-8"
		if isAbsoluteDirectory(filepath.Join(localeDir, locale)) {
			return locale
		}
	}
	return fallbackUTF8Locale
}
