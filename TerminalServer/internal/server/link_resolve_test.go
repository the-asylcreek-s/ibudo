package server

import (
	"ibudo-terminal-server/internal/linktarget"
	"testing"
)

func TestResolveLinkPath(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, path, cwd, home, want string // want "" is unresolved
	}{
		// absolutePathsAreNormalised
		{"absolute normalised", "/a/./b/../c//d/", "", "", "/a/c/d"},
		{"absolute above root", "/../a", "", "", "/a"},
		// relativePathsJoinTheCWD
		{"relative", "src/a.swift", "/p", "", "/p/src/a.swift"},
		{"relative dot", "./a.swift", "/p/q", "", "/p/q/a.swift"},
		{"relative dot dot", "../a.swift", "/p/q", "", "/p/a.swift"},
		// relativePathsNeedAnAbsoluteCWD
		{"relative without cwd", "a.swift", "", "", ""},
		{"relative with relative cwd", "a.swift", "p", "", ""},
		// tildeExpandsOnlyWithAHome
		{"tilde path", "~/a", "/p", "/Users/me", "/Users/me/a"},
		{"tilde alone", "~", "/p", "/Users/me", "/Users/me"},
		{"tilde without home", "~/a", "/p", "", ""},
		{"tilde user", "~other/a", "/p", "/Users/me", ""},
		// variablesStayUnresolved
		{"variable", "$HOME/a", "/p", "/Users/me", ""},
		// resolvedPathsAreValidRemotePaths
		{"dot dot in the middle", "../x/./y.txt", "/a/b", "", "/a/x/y.txt"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, ok := linktarget.ResolvePath(tc.path, tc.cwd, tc.home)
			if got != tc.want || ok != (tc.want != "") {
				t.Fatalf("got %q, %v; want %q", got, ok, tc.want)
			}
			if ok && !validRemotePath(got) {
				t.Fatal("not a valid remote path", got)
			}
		})
	}
}
