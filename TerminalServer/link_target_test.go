package main

import (
	"os"
	"path/filepath"
	"testing"
)

// Each case names the Swift case it ports, from
// SwiftPMTests/IbudoCoreSwiftPMTests/TerminalLinkTargetSwiftPMTests.swift and
// FilePreviewSymlinkTargetSwiftPMTests.swift.

func TestParseLinkTarget(t *testing.T) {
	for _, tc := range []struct {
		name, text, file string
		line             int
		ok               bool
	}{
		// parsesFilePaths
		{"parsesFilePaths relative", "src/foo.swift", "src/foo.swift", 0, true},
		{"parsesFilePaths dot", "./foo.swift", "./foo.swift", 0, true},
		{"parsesFilePaths dot dot", "../foo.swift", "../foo.swift", 0, true},
		{"parsesFilePaths absolute", "/abs/foo.swift", "/abs/foo.swift", 0, true},
		{"parsesFilePaths tilde", "~/foo.swift", "~/foo.swift", 0, true},
		{"parsesFilePaths line", "src/foo.swift:42", "src/foo.swift", 42, true},
		{"parsesFilePaths line and column", "/abs/foo.swift:42:7", "/abs/foo.swift", 42, true},
		{"parsesFilePaths bare name line", "foo.swift:42", "foo.swift", 42, true},
		{"parsesFilePaths trailing colon", "src/foo.swift:", "src/foo.swift:", 0, true},
		{"parsesFilePaths zero line", "src/foo.swift:0", "src/foo.swift:0", 0, true},
		{"parsesFilePaths non-numeric segment", "src/foo.swift:a:3", "src/foo.swift:a", 3, true},
		{"parsesFilePaths at most two numbers", "a:1:2:3", "a:1", 2, true},
		// fileURLsAreFilesOnThePanesHost
		{"file URL escaped space", "file:///tmp/a%20b.txt", "/tmp/a b.txt", 0, true},
		{"file URL one slash", "file:/tmp/a.txt", "/tmp/a.txt", 0, true},
		{"file URL upper case scheme", "FILE:///tmp/a.txt", "/tmp/a.txt", 0, true},
		{"file URL localhost", "file://localhost/tmp/a.txt", "/tmp/a.txt", 0, true},
		{"file URL own hostname", "file://some-host.local/tmp/a.txt", "/tmp/a.txt", 0, true},
		{"file URL line", "file:///tmp/a.txt:42", "/tmp/a.txt", 42, true},
		// fileURLsWithoutAnAbsolutePathAreExternal
		{"file URL empty", "file:", "", 0, false},
		{"file URL host only", "file://host", "", 0, false},
		{"file URL relative", "file:relative.txt", "", 0, false},
		// urlsAreExternal
		{"http", "http://example.com/a", "", 0, false},
		{"https port", "https://example.com:8080/a", "", 0, false},
		{"HTTPS", "HTTPS://example.com", "", 0, false},
		{"ftp", "ftp://host/x", "", 0, false},
		{"git", "git://host/x", "", 0, false},
		{"ssh://", "ssh://host/x", "", 0, false},
		{"ipfs", "ipfs://cid", "", 0, false},
		{"ipns", "ipns://name", "", 0, false},
		{"gemini", "gemini://host", "", 0, false},
		{"gopher", "gopher://host", "", 0, false},
		{"mailto", "mailto:a@b.c", "", 0, false},
		{"MAILTO", "MAILTO:a@b.c", "", 0, false},
		{"ssh:", "ssh:host", "", 0, false},
		{"tel", "tel:5551234", "", 0, false},
		{"magnet", "magnet:?xt=urn:btih:abc", "", 0, false},
		{"news", "news:comp.lang.swift", "", 0, false},
		// nameColonNumberStaysAFile
		{"name colon number", "foo:42", "foo", 42, true},
		{"tel.txt", "tel.txt:7", "tel.txt", 7, true},
		// rejectsUnusableText
		{"empty", "", "", 0, false},
		{"control character", "a\x07b", "", 0, false},
		{"format character", "a\u202eb", "", 0, false},
		{"colon number only", ":42", "", 0, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			file, line, ok := parseLinkTarget(tc.text)
			if file != tc.file || line != tc.line || ok != tc.ok {
				t.Fatalf("parseLinkTarget(%q) = %q, %d, %v; want %q, %d, %v", tc.text, file, line, ok, tc.file, tc.line, tc.ok)
			}
		})
	}
}

func TestResolveLinkPath(t *testing.T) {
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
			got, ok := resolveLinkPath(tc.path, tc.cwd, tc.home)
			if got != tc.want || ok != (tc.want != "") {
				t.Fatalf("got %q, %v; want %q", got, ok, tc.want)
			}
			if ok && !validRemotePath(got) {
				t.Fatal("not a valid remote path", got)
			}
		})
	}
}

func TestLinkRoot(t *testing.T) {
	for _, tc := range []struct{ name, file, cwd, want string }{
		// rootIsTheCWDWhenItContainsTheFile
		{"cwd contains the file", "/p/src/a.swift", "/p", "/p"},
		{"cwd with a trailing slash", "/p/a.swift", "/p/", "/p"},
		{"cwd is the filesystem root", "/a.swift", "/", "/"},
		// rootIsTheFilesFolderOtherwise
		{"file elsewhere", "/other/a.swift", "/p", "/other"},
		{"name prefix is not a parent", "/pq/a.swift", "/p", "/pq"},
		{"file is the cwd", "/p", "/p", "/"},
		{"no cwd", "/p/a.swift", "", "/p"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := linkRoot(tc.file, tc.cwd); got != tc.want {
				t.Fatalf("got %q, want %q", got, tc.want)
			}
		})
	}
}

func TestEscapedLinkTarget(t *testing.T) {
	// targetOutsideTheRootIsRootedAtItsOwnFolder
	target, root, escaped := escapedLinkTarget("/nix/store/abc-home-files/.zshrc", "/Users/me")
	if !escaped || target != "/nix/store/abc-home-files/.zshrc" || root != "/nix/store/abc-home-files" {
		t.Fatal(target, root, escaped)
	}
	// targetsInsideTheRootAreNotFollowed
	for _, tc := range []struct{ path, root string }{{"/Users/me/a.txt", "/Users/me"}, {"/Users/me", "/Users/me"}, {"/a.txt", "/"}} {
		if _, _, escaped := escapedLinkTarget(tc.path, tc.root); escaped {
			t.Fatal("followed", tc)
		}
	}
	// siblingFolderSharingTheRootPrefixIsOutside
	if _, root, escaped := escapedLinkTarget("/Users/me-other/a.txt", "/Users/me"); !escaped || root != "/Users/me-other" {
		t.Fatal(root, escaped)
	}
	// a target directly under the filesystem root is rooted at "/"
	if _, root, escaped := escapedLinkTarget("/a.txt", "/Users/me"); !escaped || root != "/" {
		t.Fatal(root, escaped)
	}
}

// resolvesRealLinks
func TestLocalLinkEscapeResolvesRealLinks(t *testing.T) {
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	root, outside := filepath.Join(base, "root"), filepath.Join(base, "outside")
	for _, dir := range []string{root, outside} {
		if err := os.Mkdir(dir, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	for _, file := range []string{filepath.Join(outside, "real.txt"), filepath.Join(root, "own.txt")} {
		if err := os.WriteFile(file, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	escaping, inside := filepath.Join(root, "escaping"), filepath.Join(root, "inside")
	if err := os.Symlink(filepath.Join(outside, "real.txt"), escaping); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("own.txt", inside); err != nil {
		t.Fatal(err)
	}

	if target, folder, escaped := localLinkEscape(escaping, root); !escaped || target != filepath.Join(outside, "real.txt") || folder != outside {
		t.Fatal(target, folder, escaped)
	}
	for _, file := range []string{inside, filepath.Join(root, "missing")} {
		if _, _, escaped := localLinkEscape(file, root); escaped {
			t.Fatal("followed", file)
		}
	}
}
