package server

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"ibudo-terminal-server/internal/git"
)

type filesWatchReply struct {
	After                  uint64   `json:"after"`
	Changed                bool     `json:"changed"`
	Rescan                 bool     `json:"rescan"`
	Watching               bool     `json:"watching"`
	Directories            []string `json:"directories"`
	InvalidatedDirectories []string `json:"invalidatedDirectories"`
}

func TestSSHFilesWatchFollowsAFolderThroughTheHelper(t *testing.T) {
	t.Parallel()
	h, _ := sshLinkHost(t, "")
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "a.txt"), nil, 0o600); err != nil {
		t.Fatal(err)
	}

	call := func(after uint64) filesWatchReply {
		t.Helper()
		response := sshIndexCall(t, h, "ssh.files.watch", map[string]any{"root": root, "after": after})
		var reply filesWatchReply
		if response.Error != nil || json.Unmarshal(response.Result, &reply) != nil {
			t.Fatalf("watch %+v %s", response.Error, response.Result)
		}
		return reply
	}
	baseline := call(0)
	if !baseline.Watching || baseline.After == 0 || baseline.Changed {
		t.Fatalf("baseline %+v", baseline)
	}

	if err := os.WriteFile(filepath.Join(root, "new.txt"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	cursor, found := baseline.After, false
	for deadline := time.Now().Add(30 * time.Second); !found && time.Now().Before(deadline); {
		reply := call(cursor)
		cursor = reply.After
		found = slices.Contains(reply.Directories, "") || slices.Contains(reply.Directories, ".")
	}
	if !found {
		t.Fatal("the created file never arrived as a change of the root")
	}
}

func TestSSHFilesWatchPathsViewReportsTheChangedFile(t *testing.T) {
	t.Parallel()
	h, _ := sshLinkHost(t, "")
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	call := func(after uint64) (uint64, []string) {
		t.Helper()
		response := sshIndexCall(t, h, "ssh.files.watch", map[string]any{"root": root, "after": after, "view": "paths"})
		var reply struct {
			After uint64   `json:"after"`
			Paths []string `json:"paths"`
		}
		if response.Error != nil || json.Unmarshal(response.Result, &reply) != nil {
			t.Fatalf("watch %+v %s", response.Error, response.Result)
		}
		return reply.After, reply.Paths
	}
	cursor, _ := call(0)
	if err := os.WriteFile(filepath.Join(root, "main.go"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	found := false
	for deadline := time.Now().Add(30 * time.Second); !found && time.Now().Before(deadline); {
		var paths []string
		cursor, paths = call(cursor)
		found = slices.Contains(paths, "main.go")
	}
	if !found {
		t.Fatal("the written file never arrived as a path")
	}
}

func TestSSHFilesWatchChecksTheConnectionBeforeTheHelper(t *testing.T) {
	t.Parallel()
	h, connection := sshLinkHost(t, "")
	root := t.TempDir()
	for name, tc := range map[string]struct {
		fields map[string]any
		code   string
	}{
		"another generation": {map[string]any{"root": root, "after": 0, "generation": "B0000000-0000-4000-8000-000000000002"}, "stale_generation"},
		"another session":    {map[string]any{"root": root, "after": 0, "sessionID": "session-2"}, "stale_session"},
		"no session":         {map[string]any{"root": root, "after": 0, "sessionID": ""}, "invalid_request"},
		"no root":            {map[string]any{"root": "", "after": 0}, "invalid_request"},
		"no cursor":          {map[string]any{"root": root}, "invalid_request"},
		"an unknown view":    {map[string]any{"root": root, "after": 0, "view": "everything"}, "invalid_request"},
		"an extra field":     {map[string]any{"root": root, "after": 0, "extra": true}, "invalid_request"},
		"unknown connection": {map[string]any{"root": root, "after": 0, "connectionID": "missing"}, "stale_generation"},
	} {
		if got := sshIndexCode(sshIndexCall(t, h, "ssh.files.watch", tc.fields)); got != tc.code {
			t.Errorf("%s: %q, want %q", name, got, tc.code)
		}
	}
	if got := sshIndexCode(sshIndexCall(t, h, "ssh.files.watch", map[string]any{"root": filepath.Join(root, "missing"), "after": 0})); got != "not_found" {
		t.Errorf("a missing root: %q", got)
	}

	connection.setHelper(h.owner, func(helper *sshHelperSnapshot) { helper.State = "starting" })
	if got := sshIndexCode(sshIndexCall(t, h, "ssh.files.watch", map[string]any{"root": root, "after": 0})); got != "helper_unavailable" {
		t.Errorf("a helper that is not ready: %q", got)
	}
}

func TestSSHGitRemoteWatchReportsPathsThroughTheHelper(t *testing.T) {
	t.Parallel()
	h, _ := sshLinkHost(t, "")
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	for _, directory := range []string{".git", "skip"} {
		if err := os.MkdirAll(filepath.Join(root, directory), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	remote := h.owner.sshGitRemoteWatch(linkSSHConnectionID, linkSSHGeneration, "session-1")
	watch := func(ctx context.Context, root string, after uint64) (git.RemoteChanges, string) {
		return remote(ctx, root, after, []string{"skip"})
	}

	baseline, code := watch(context.Background(), root, 0)
	if code != "" || !baseline.Watching || baseline.After == 0 {
		t.Fatalf("baseline %+v %q", baseline, code)
	}
	// Written first, so it has been reported or left out by the time the HEAD write arrives.
	if err := os.WriteFile(filepath.Join(root, "skip", "out"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, ".git", "HEAD"), []byte("ref: refs/heads/main\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	cursor, found := baseline.After, false
	for deadline := time.Now().Add(30 * time.Second); !found && time.Now().Before(deadline); {
		changes, code := watch(context.Background(), root, cursor)
		if code != "" {
			t.Fatalf("watch: %q", code)
		}
		if slices.Contains(changes.Paths, "skip/out") {
			t.Fatalf("a noise folder was followed: %v", changes.Paths)
		}
		cursor = changes.After
		found = slices.Contains(changes.Paths, ".git/HEAD")
	}
	if !found {
		t.Fatal("the HEAD write never arrived as a path")
	}

	stale := h.owner.sshGitRemoteWatch(linkSSHConnectionID, "B0000000-0000-4000-8000-000000000002", "session-1")
	if _, code := stale(context.Background(), root, 0, nil); code != "stale_generation" {
		t.Errorf("another generation: %q", code)
	}
}

// A poll the caller ends (git.watch's bound, or a sibling root that woke first) is "cancelled", which
// git.watch reads as no change. Anything else would be taken for a failed watch.
func TestSSHGitRemoteWatchReportsAPollTheCallerEndedAsCancelled(t *testing.T) {
	t.Parallel()
	h, _ := sshLinkHost(t, "")
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	remote := h.owner.sshGitRemoteWatch(linkSSHConnectionID, linkSSHGeneration, "session-1")
	watch := func(ctx context.Context, root string, after uint64) (git.RemoteChanges, string) {
		return remote(ctx, root, after, nil)
	}
	baseline, code := watch(context.Background(), root, 0)
	if code != "" || baseline.After == 0 {
		t.Fatalf("baseline %+v %q", baseline, code)
	}

	ends := map[string]func() (context.Context, context.CancelFunc){
		"expired": func() (context.Context, context.CancelFunc) {
			return context.WithTimeout(context.Background(), 100*time.Millisecond)
		},
		"cancelled": func() (context.Context, context.CancelFunc) {
			ctx, cancel := context.WithCancel(context.Background())
			time.AfterFunc(100*time.Millisecond, cancel)
			return ctx, cancel
		},
	}
	cursor := baseline.After
	for name, end := range ends {
		// FSEvents can still report the temp root's own creation after the baseline; step past it.
		for attempt := 0; ; attempt++ {
			ctx, cancel := end()
			changes, code := watch(ctx, root, cursor)
			cancel()
			if code == "" && attempt < 3 {
				cursor = changes.After
				continue
			}
			if code != "cancelled" {
				t.Errorf("%s: %q, want cancelled", name, code)
			}
			break
		}
	}
}
