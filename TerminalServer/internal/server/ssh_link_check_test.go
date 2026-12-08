package server

import (
	"context"
	"encoding/json"
	"errors"
	"slices"
	"sync"
	"testing"
	"time"

	"ibudo-remote/sshclient"
)

// fakeSSHHost answers fs.stat and fs.resolve from tables, as the Swift tests'
// Host does in SSHLinkCheckSwiftPMTests.swift, and records what was asked. An
// unlisted stat is a file; an unlisted resolve is a helper that does not know
// the method (the Swift `.unavailable`).
type fakeSSHHost struct {
	mu            sync.Mutex
	stats         map[string]fakeAnswer
	resolved      map[string]fakeAnswer
	asked         map[string]bool
	resolvedPaths map[string]bool
	// statWaitsForResolve holds a stat until the same path's resolve was asked,
	// as when both are in flight.
	statWaitsForResolve            bool
	resolveAskedBeforeStatAnswered bool
}

type fakeAnswer struct {
	kind, path string // a response: stat's kind, or resolve's path and kind
	code       string // the helper's error code
	err        error  // a transport error
	malformed  bool   // a response that is not the expected object
}

func newFakeSSHHost() *fakeSSHHost {
	return &fakeSSHHost{stats: map[string]fakeAnswer{}, resolved: map[string]fakeAnswer{}, asked: map[string]bool{}, resolvedPaths: map[string]bool{}}
}

func (f *fakeSSHHost) Request(_ context.Context, channel sshclient.Channel, payload []byte) (sshclient.Frame, error) {
	var request struct{ Method, Root, Path string }
	if channel != sshclient.FilesystemChannel || json.Unmarshal(payload, &request) != nil {
		return sshclient.Frame{}, errors.New("unexpected request")
	}
	f.mu.Lock()
	f.asked[request.Method] = true
	if request.Method == "fs.resolve" {
		f.resolvedPaths[request.Path] = true
	}
	f.mu.Unlock()
	var answer fakeAnswer
	switch request.Method {
	case "fs.stat":
		if f.statWaitsForResolve {
			for range 200 {
				f.mu.Lock()
				seen := f.resolvedPaths[request.Path]
				f.mu.Unlock()
				if seen {
					break
				}
				time.Sleep(5 * time.Millisecond)
			}
			f.mu.Lock()
			f.resolveAskedBeforeStatAnswered = f.resolvedPaths[request.Path]
			f.mu.Unlock()
		}
		var ok bool
		if answer, ok = f.stats[request.Path]; !ok {
			answer = fakeAnswer{kind: "file"}
		}
	case "fs.resolve":
		var ok bool
		if answer, ok = f.resolved[request.Path]; !ok {
			answer = fakeAnswer{code: "unsupported_method"}
		}
	}
	switch {
	case answer.err != nil:
		return sshclient.Frame{}, answer.err
	case answer.code != "":
		body, _ := json.Marshal(map[string]string{"code": answer.code})
		return sshclient.Frame{MessageKind: "error", Payload: body}, nil
	}
	if answer.malformed {
		return sshclient.Frame{MessageKind: "response", Payload: []byte("[]")}, nil
	}
	body, _ := json.Marshal(map[string]any{"kind": answer.kind, "path": answer.path, "size": 1})
	return sshclient.Frame{MessageKind: "response", Payload: body}, nil
}

func (f *fakeSSHHost) methods() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	var methods []string
	for method := range f.asked {
		methods = append(methods, method)
	}
	slices.Sort(methods)
	return methods
}

// result is what the check decided: the path and root to open, or a refusal code.
type linkCheckResult struct{ path, root, code string }

func (f *fakeSSHHost) check(path string, options ...string) linkCheckResult {
	root, sessionRoot := "/work", "/work"
	if len(options) > 0 {
		root = options[0]
	}
	if len(options) > 1 {
		sessionRoot = options[1]
	}
	file, openRoot, err := checkSSHLink(context.Background(), f, path, root, sessionRoot)
	return linkCheckOutcome(file, openRoot, err)
}

func linkCheckOutcome(path, root string, err error) linkCheckResult {
	var refusal sessionRefusal
	if errors.As(err, &refusal) {
		return linkCheckResult{code: string(refusal)}
	}
	if err != nil {
		return linkCheckResult{code: err.Error()}
	}
	return linkCheckResult{path: path, root: root}
}

func (f *fakeSSHHost) link(path, target, kind string) {
	f.stats[path] = fakeAnswer{kind: "symlink"}
	f.resolved[path] = fakeAnswer{path: target, kind: kind}
}

// Each test names the Swift test it ports.
func TestSSHLinkCheck(t *testing.T) {
	t.Parallel()
	type tc struct {
		name  string
		setup func(f *fakeSSHHost)
		path  string
		opts  []string
		want  linkCheckResult
	}
	for _, c := range []tc{
		{"aRegularFileOpensAsWritten", func(f *fakeSSHHost) {
			f.resolved["/work/a.txt"] = fakeAnswer{path: "/private/work/a.txt", kind: "file"} // A folder reached through a link.
		}, "/work/a.txt", nil, linkCheckResult{"/work/a.txt", "/work", ""}},
		{"aLinkInsideTheRootOpensAtItsTargetInTheSameRoot", func(f *fakeSSHHost) {
			f.link("/work/link", "/work/src/real.txt", "file")
		}, "/work/link", nil, linkCheckResult{"/work/src/real.txt", "/work", ""}},
		{"aLinkLeavingTheRootOpensRootedAtItsTargetsFolder", func(f *fakeSSHHost) {
			f.link("/work/link", "/nix/store/abc/conf", "file")
		}, "/work/link", nil, linkCheckResult{"/nix/store/abc/conf", "/nix/store/abc", ""}},
		{"aParentFolderLinkLeavingTheRootIsFollowedToo", func(f *fakeSSHHost) {
			f.stats["/work/dir/a.txt"] = fakeAnswer{code: "invalid_path"}
			f.resolved["/work/dir/a.txt"] = fakeAnswer{path: "/srv/a.txt", kind: "file"}
		}, "/work/dir/a.txt", nil, linkCheckResult{"/srv/a.txt", "/srv", ""}},
		{"aPathOutsideTheSessionRootIsResolvedWithoutAStat", func(f *fakeSSHHost) {
			f.resolved["/etc/alternatives/editor"] = fakeAnswer{path: "/usr/bin/vim", kind: "file"}
		}, "/etc/alternatives/editor", []string{"/etc/alternatives"}, linkCheckResult{"/usr/bin/vim", "/usr/bin", ""}},
		{"aPlainFileOutsideTheSessionRootOpensAsWritten", func(f *fakeSSHHost) {
			f.resolved["/etc/hosts"] = fakeAnswer{path: "/etc/hosts", kind: "file"}
		}, "/etc/hosts", []string{"/etc"}, linkCheckResult{"/etc/hosts", "/etc", ""}},
		// linksToFoldersAndDanglingLinksAreRefused
		{"linksToFoldersAreRefused", func(f *fakeSSHHost) { f.link("/work/dirlink", "/srv/folder", "directory") },
			"/work/dirlink", nil, linkCheckResult{code: "link_is_directory"}},
		{"danglingLinksAreRefused", func(f *fakeSSHHost) {
			f.stats["/work/gone"] = fakeAnswer{kind: "symlink"}
			f.resolved["/work/gone"] = fakeAnswer{code: "not_found"}
		}, "/work/gone", nil, linkCheckResult{code: "link_not_found"}},
		{"linkLoopsAreRefused (aLinkLoopSaysSo)", func(f *fakeSSHHost) {
			f.stats["/work/loop"] = fakeAnswer{kind: "symlink"}
			f.resolved["/work/loop"] = fakeAnswer{code: "invalid_path"}
		}, "/work/loop", nil, linkCheckResult{code: "link_loop"}},
		{"linksToPipesAreRefused", func(f *fakeSSHHost) { f.link("/work/pipe", "/srv/pipe", "other") },
			"/work/pipe", nil, linkCheckResult{code: "link_not_regular"}},
		// foldersAndMissingPathsAreRefused
		{"foldersAreRefused", func(f *fakeSSHHost) { f.stats["/work/dir"] = fakeAnswer{kind: "directory"} },
			"/work/dir", nil, linkCheckResult{code: "link_is_directory"}},
		{"missingPathsAreRefused", func(f *fakeSSHHost) { f.stats["/work/none"] = fakeAnswer{code: "not_found"} },
			"/work/none", nil, linkCheckResult{code: "link_not_found"}},
		{"aPathThroughAFileIsMissing", func(f *fakeSSHHost) { f.stats["/work/a/b"] = fakeAnswer{code: "not_directory"} },
			"/work/a/b", nil, linkCheckResult{code: "link_not_found"}},
		{"aFifoIsNotARegularFile", func(f *fakeSSHHost) { f.stats["/work/pipe"] = fakeAnswer{kind: "other"} },
			"/work/pipe", nil, linkCheckResult{code: "link_not_regular"}},
		// anOldHelperRefusesALinkItCannotResolveButLetsOtherPathsThrough
		{"anOldHelperRefusesALinkItCannotResolve", func(f *fakeSSHHost) {
			f.stats["/work/link"] = fakeAnswer{kind: "symlink"}
			f.resolved["/work/link"] = fakeAnswer{code: "unsupported_method"}
		}, "/work/link", nil, linkCheckResult{code: "link_unresolvable"}},
		{"anUnreachableResolveOfAPathNotKnownToBeALinkLetsTheOpenGoOn", func(f *fakeSSHHost) {
			f.resolved["/etc/x"] = fakeAnswer{code: "unsupported_method"}
		}, "/etc/x", []string{"/etc"}, linkCheckResult{"/etc/x", "/etc", ""}},
		// aStatThatCannotBeAnsweredLetsTheOpenGoOn
		{"aStatThatCannotBeAnsweredLetsTheOpenGoOn", func(f *fakeSSHHost) {
			f.stats["/work/a"] = fakeAnswer{err: errors.New("deadline")}
		}, "/work/a", nil, linkCheckResult{"/work/a", "/work", ""}},
		{"aStatThatFailsOtherwiseLetsTheOpenGoOn", func(f *fakeSSHHost) { f.stats["/work/a"] = fakeAnswer{code: "permission_denied"} },
			"/work/a", nil, linkCheckResult{"/work/a", "/work", ""}},
		// A link whose resolve cannot reach the helper at all. The Swift
		// staleContext/cancelled cases have no analog here: a helper session that
		// changes during the check is stale_context in the run phase.
		{"aLinkWhoseHelperWentAwayIsRefused", func(f *fakeSSHHost) {
			f.stats["/work/link"] = fakeAnswer{kind: "symlink"}
			f.resolved["/work/link"] = fakeAnswer{err: errors.New("closed")}
		}, "/work/link", nil, linkCheckResult{code: "helper_unavailable"}},
		// Swift's protocolFailure: the helper answered, so it is not a lost helper.
		{"aLinkWhoseResolveReplyIsMalformedIsRefused", func(f *fakeSSHHost) {
			f.stats["/work/link"] = fakeAnswer{kind: "symlink"}
			f.resolved["/work/link"] = fakeAnswer{malformed: true}
		}, "/work/link", nil, linkCheckResult{code: "link_unresolvable"}},
		// `fs.resolve` answers with every link followed, the folder itself included, so the
		// target is judged against the resolved root and kept in terms of the root as written.
		{"aLinkInAFolderReachedThroughALinkIsNotReRooted", func(f *fakeSSHHost) {
			f.resolved["/tmp/proj"] = fakeAnswer{path: "/private/tmp/proj", kind: "directory"}
			f.link("/tmp/proj/link", "/private/tmp/proj/src/target.txt", "file")
		}, "/tmp/proj/link", []string{"/tmp/proj", "/tmp/proj"}, linkCheckResult{"/tmp/proj/src/target.txt", "/tmp/proj", ""}},
		{"aLinkLeavingAFolderReachedThroughALinkIsRootedAtItsTarget", func(f *fakeSSHHost) {
			f.resolved["/tmp/proj"] = fakeAnswer{path: "/private/tmp/proj", kind: "directory"}
			f.link("/tmp/proj/conf", "/nix/store/abc/conf", "file")
		}, "/tmp/proj/conf", []string{"/tmp/proj", "/tmp/proj"}, linkCheckResult{"/nix/store/abc/conf", "/nix/store/abc", ""}},
		{"aPlainFileOutsideTheSessionRootKeepsItsPathWhenTheHostResolvesItElsewhere", func(f *fakeSSHHost) {
			f.resolved["/etc"] = fakeAnswer{path: "/private/etc", kind: "directory"}
			f.resolved["/etc/hosts"] = fakeAnswer{path: "/private/etc/hosts", kind: "file"}
		}, "/etc/hosts", []string{"/etc"}, linkCheckResult{"/etc/hosts", "/etc", ""}},
		{"aLinkOutsideTheSessionRootStaysInItsOwnFolderWhenThatFolderIsALink", func(f *fakeSSHHost) {
			f.resolved["/tmp/x"] = fakeAnswer{path: "/private/tmp/x", kind: "directory"}
			f.resolved["/tmp/x/link"] = fakeAnswer{path: "/private/tmp/x/real.txt", kind: "file"}
		}, "/tmp/x/link", []string{"/tmp/x"}, linkCheckResult{"/tmp/x/real.txt", "/tmp/x", ""}},
		// The helper resolves "/" to "/" and the root as written is a folder.
		{"aLinkUnderTheFilesystemRoot", func(f *fakeSSHHost) {
			f.resolved["/"] = fakeAnswer{path: "/", kind: "directory"}
			f.link("/link", "/real.txt", "file")
		}, "/link", []string{"/", "/"}, linkCheckResult{"/real.txt", "/", ""}},
		{"aRootThroughALinkWithTheFilesystemRootAsWritten", func(f *fakeSSHHost) {
			f.resolved["/"] = fakeAnswer{path: "/", kind: "directory"}
			f.resolved["/work/link"] = fakeAnswer{path: "/work/real.txt", kind: "file"}
		}, "/work/link", []string{"/", "/work"}, linkCheckResult{"/work/real.txt", "/", ""}},
	} {
		t.Run(c.name, func(t *testing.T) {
			f := newFakeSSHHost()
			c.setup(f)
			if got := f.check(c.path, c.opts...); got != c.want {
				t.Fatalf("got %+v, want %+v", got, c.want)
			}
		})
	}
}

// aLinkCostsOneRoundTripBecauseStatAndResolveGoOutTogether
func TestSSHLinkCheckSendsStatAndResolveTogether(t *testing.T) {
	t.Parallel()
	f := newFakeSSHHost()
	f.statWaitsForResolve = true
	f.link("/work/link", "/work/real.txt", "file")
	if got := f.check("/work/link"); got != (linkCheckResult{"/work/real.txt", "/work", ""}) {
		t.Fatal(got)
	}
	if !slices.Equal(f.methods(), []string{"fs.resolve", "fs.stat"}) || !f.resolveAskedBeforeStatAnswered {
		t.Fatal(f.methods(), f.resolveAskedBeforeStatAnswered)
	}
}

// aPathOutsideTheSessionRootIsResolvedWithoutAStat: nothing to stat.
func TestSSHLinkCheckOutsideTheSessionRootAsksOnlyResolve(t *testing.T) {
	t.Parallel()
	f := newFakeSSHHost()
	f.resolved["/etc/alternatives/editor"] = fakeAnswer{path: "/usr/bin/vim", kind: "file"}
	f.check("/etc/alternatives/editor", "/etc/alternatives")
	if !slices.Equal(f.methods(), []string{"fs.resolve"}) {
		t.Fatal(f.methods())
	}
}

func TestSSHLinkFollow(t *testing.T) {
	t.Parallel()
	// aTreeLinkIsJudgedAgainstTheResolvedTreeRoot
	f := newFakeSSHHost()
	f.resolved["/tmp/proj"] = fakeAnswer{path: "/private/tmp/proj", kind: "directory"}
	f.resolved["/tmp/proj/link"] = fakeAnswer{path: "/private/tmp/proj/real.md", kind: "file"}
	file, root, err := followSSHLink(context.Background(), f, "/tmp/proj/link", "/tmp/proj", "/tmp/proj", true)
	if got := linkCheckOutcome(file, root, err); got != (linkCheckResult{"/tmp/proj/real.md", "/tmp/proj", ""}) {
		t.Fatal(got)
	}

	// followResolvesOnlyWhenAskedAndKeepsTheTreeRoot
	f = newFakeSSHHost()
	f.resolved["/work/link"] = fakeAnswer{path: "/work/real.md", kind: "file"}
	file, root, err = followSSHLink(context.Background(), f, "/work/link", "/work", "/work", true)
	if got := linkCheckOutcome(file, root, err); got != (linkCheckResult{"/work/real.md", "/work", ""}) || !slices.Equal(f.methods(), []string{"fs.resolve"}) {
		t.Fatal(got, f.methods())
	}
}

func TestRebasedLinkPath(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct{ path, resolvedRoot, root, want string }{
		{"/private/tmp/proj/a", "/private/tmp/proj", "/tmp/proj", "/tmp/proj/a"},
		{"/a/b", "/", "/", "/a/b"},
		{"/a/b", "/", "/x", "/x/a/b"},
		{"/private/a/b", "/private", "/", "/a/b"},
		{"/private", "/private", "/", "/"},
	} {
		if got := rebasedLinkPath(tc.path, tc.resolvedRoot, tc.root); got != tc.want {
			t.Fatalf("%+v: got %q", tc, got)
		}
	}
}
