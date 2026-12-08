package server

import (
	"os"
	"path/filepath"
	"testing"
)

func TestResolveHostUTF8Locale(t *testing.T) {
	t.Parallel()
	localeDir := t.TempDir()
	if err := os.Mkdir(filepath.Join(localeDir, "en_GB.UTF-8"), 0700); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct{ appleLocale, want string }{
		{"en_GB\n", "en_GB.UTF-8"},
		{"en_GB@currency=GBP\n", "en_GB.UTF-8"},
		{"en_NG", "en_US.UTF-8"},
		{"en", "en_US.UTF-8"},
		{"", "en_US.UTF-8"},
	} {
		if got := resolveHostUTF8Locale(func() string { return tc.appleLocale }, localeDir); got != tc.want {
			t.Errorf("AppleLocale %q resolved to %q, want %q", tc.appleLocale, got, tc.want)
		}
	}
}
