package server

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

// sshIndexCall sends one ssh.files.index.* request to a host whose SSH connection is served by the
// real filesystem helper, so the helper's reply is what the owner passes on.
func sshIndexCall(t *testing.T, h *hostServices, method string, fields map[string]any) hostapi.Response {
	t.Helper()
	request := map[string]any{"connectionID": linkSSHConnectionID, "generation": linkSSHGeneration, "sessionID": "session-1"}
	for key, value := range fields {
		request[key] = value
	}
	payload, err := json.Marshal(request)
	if err != nil {
		t.Fatal(err)
	}
	return h.execute(context.Background(), hostapi.Request{
		Version: hostapi.Version, ID: "index-test", Identity: &h.identity, Method: method, Payload: payload,
	})
}

func sshIndexCode(response hostapi.Response) string {
	if response.Error == nil {
		return ""
	}
	return response.Error.Code
}

func TestSSHFilesIndexOpensPagesAndRefreshesThroughTheHelper(t *testing.T) {
	t.Parallel()
	h, _ := sshLinkHost(t, "")
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"a.txt", "src/b.go", "skip/c"} {
		if err := os.MkdirAll(filepath.Dir(filepath.Join(root, name)), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(root, name), nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}

	opened := sshIndexCall(t, h, "ssh.files.index.open", map[string]any{"root": root, "noise": []string{"skip"}})
	if opened.Error != nil {
		t.Fatalf("open: %+v", opened.Error)
	}
	var open struct {
		Generation string   `json:"generation"`
		Cursor     uint64   `json:"cursor"`
		Token      string   `json:"token"`
		Pages      int      `json:"pages"`
		Total      int      `json:"total"`
		Limited    []string `json:"limited"`
	}
	if json.Unmarshal(opened.Result, &open) != nil || open.Generation == "" || open.Total != 3 || open.Pages != 1 || open.Limited == nil {
		t.Fatalf("opened %s", opened.Result)
	}

	page := sshIndexCall(t, h, "ssh.files.index.page", map[string]any{"root": root, "token": open.Token, "page": 0})
	var records []struct {
		Path string `json:"p"`
		Kind string `json:"k"`
	}
	if page.Error != nil || json.Unmarshal(page.Result, &records) != nil || len(records) != 3 {
		t.Fatalf("page %+v %s", page.Error, page.Result)
	}
	if again := sshIndexCall(t, h, "ssh.files.index.page", map[string]any{"root": root, "token": open.Token, "page": 0}); sshIndexCode(again) != "stale_cursor" {
		t.Fatalf("the last page releases the snapshot: %q", sshIndexCode(again))
	}

	if err := os.WriteFile(filepath.Join(root, "src", "new.go"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	// A helper that watches the root serves what its watch has fed, which takes a moment after the write;
	// one that does not scans the root on each refresh.
	var paths []string
	cursor := open.Cursor
	for deadline := time.Now().Add(20 * time.Second); !slices.Contains(paths, "src/new.go") && time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
		refreshed := sshIndexCall(t, h, "ssh.files.index.refresh", map[string]any{"root": root, "indexGeneration": open.Generation, "cursor": cursor})
		var refresh struct {
			Cursor  uint64 `json:"cursor"`
			Reset   bool   `json:"reset"`
			Upserts []struct {
				Path string `json:"p"`
			} `json:"upserts"`
		}
		if refreshed.Error != nil || json.Unmarshal(refreshed.Result, &refresh) != nil || refresh.Reset {
			t.Fatalf("refresh %+v %s", refreshed.Error, refreshed.Result)
		}
		cursor = refresh.Cursor
		for _, upsert := range refresh.Upserts {
			paths = append(paths, upsert.Path)
		}
	}
	if !slices.Contains(paths, "src/new.go") {
		t.Fatalf("upserts %q", paths)
	}

	reset := sshIndexCall(t, h, "ssh.files.index.refresh", map[string]any{"root": root, "indexGeneration": "other", "cursor": 0})
	var resetReply struct {
		Reset bool `json:"reset"`
	}
	if reset.Error != nil || json.Unmarshal(reset.Result, &resetReply) != nil || !resetReply.Reset {
		t.Fatalf("an unknown index generation must reset: %+v %s", reset.Error, reset.Result)
	}
}

func TestSSHFilesIndexMapsHelperErrors(t *testing.T) {
	t.Parallel()
	h, _ := sshLinkHost(t, "")
	root := t.TempDir()
	for name, tc := range map[string]struct {
		root, code string
	}{
		"the whole disk": {"/", "too_broad"},
		"a missing root": {filepath.Join(root, "missing"), "not_found"},
	} {
		if got := sshIndexCode(sshIndexCall(t, h, "ssh.files.index.open", map[string]any{"root": tc.root})); got != tc.code {
			t.Errorf("%s: %q, want %q", name, got, tc.code)
		}
	}
	if got := sshIndexCode(sshIndexCall(t, h, "ssh.files.index.page", map[string]any{"root": root, "token": "nope", "page": 0})); got != "stale_cursor" {
		t.Errorf("an unknown token: %q", got)
	}
}

func TestSSHFilesIndexChecksTheConnectionBeforeTheHelper(t *testing.T) {
	t.Parallel()
	h, connection := sshLinkHost(t, "")
	root := t.TempDir()
	open := map[string]any{"root": root}
	for name, tc := range map[string]struct {
		fields map[string]any
		code   string
	}{
		"another generation": {map[string]any{"root": root, "generation": "B0000000-0000-4000-8000-000000000002"}, "stale_generation"},
		"another session":    {map[string]any{"root": root, "sessionID": "session-2"}, "stale_session"},
		"no session":         {map[string]any{"root": root, "sessionID": ""}, "invalid_request"},
		"no root":            {map[string]any{"root": ""}, "invalid_request"},
		"unknown connection": {map[string]any{"root": root, "connectionID": "missing"}, "stale_generation"},
	} {
		if got := sshIndexCode(sshIndexCall(t, h, "ssh.files.index.open", tc.fields)); got != tc.code {
			t.Errorf("%s: %q, want %q", name, got, tc.code)
		}
	}
	for name, tc := range map[string]struct {
		method string
		fields map[string]any
	}{
		"open with a token":        {"ssh.files.index.open", map[string]any{"root": root, "token": "1"}},
		"page without a page":      {"ssh.files.index.page", map[string]any{"root": root, "token": "1"}},
		"page with a cursor":       {"ssh.files.index.page", map[string]any{"root": root, "token": "1", "page": 0, "cursor": 1}},
		"refresh without a cursor": {"ssh.files.index.refresh", map[string]any{"root": root, "indexGeneration": "g"}},
		"refresh with a token":     {"ssh.files.index.refresh", map[string]any{"root": root, "indexGeneration": "g", "cursor": 0, "token": "1"}},
		"page with noise":          {"ssh.files.index.page", map[string]any{"root": root, "token": "1", "page": 0, "noise": []string{}}},
		"an extra field":           {"ssh.files.index.open", map[string]any{"root": root, "path": root}},
	} {
		if got := sshIndexCode(sshIndexCall(t, h, tc.method, tc.fields)); got != "invalid_request" {
			t.Errorf("%s: %q", name, got)
		}
	}

	connection.setHelper(h.owner, func(helper *sshHelperSnapshot) { helper.State = "starting" })
	if got := sshIndexCode(sshIndexCall(t, h, "ssh.files.index.open", open)); got != "helper_unavailable" {
		t.Errorf("a helper that is not ready: %q", got)
	}
}

func TestSSHFilesIndexChangesFollowsAWatchedRootThroughTheHelper(t *testing.T) {
	t.Parallel()
	h, _ := sshLinkHost(t, "")
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "a.txt"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	opened := sshIndexCall(t, h, "ssh.files.index.open", map[string]any{"root": root})
	var open struct {
		Generation string `json:"generation"`
		Cursor     uint64 `json:"cursor"`
		Watching   bool   `json:"watching"`
	}
	if opened.Error != nil || json.Unmarshal(opened.Result, &open) != nil || !open.Watching {
		t.Fatalf("a macOS helper watches the root it indexes: %+v %s", opened.Error, opened.Result)
	}

	if err := os.WriteFile(filepath.Join(root, "new.txt"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	cursor, found := open.Cursor, false
	deadline := time.Now().Add(20 * time.Second)
	for !found && time.Now().Before(deadline) {
		response := sshIndexCall(t, h, "ssh.files.index.changes", map[string]any{"root": root, "indexGeneration": open.Generation, "cursor": cursor})
		var reply struct {
			Cursor  uint64 `json:"cursor"`
			Reset   bool   `json:"reset"`
			Upserts []struct {
				Path string `json:"p"`
			} `json:"upserts"`
		}
		if response.Error != nil || json.Unmarshal(response.Result, &reply) != nil || reply.Reset {
			t.Fatalf("changes %+v %s", response.Error, response.Result)
		}
		cursor = reply.Cursor
		for _, upsert := range reply.Upserts {
			found = found || upsert.Path == "new.txt"
		}
	}
	if !found {
		t.Fatal("the created file never arrived as a delta")
	}

	reset := sshIndexCall(t, h, "ssh.files.index.changes", map[string]any{"root": root, "indexGeneration": "other", "cursor": 0})
	var resetReply struct {
		Reset bool `json:"reset"`
	}
	if reset.Error != nil || json.Unmarshal(reset.Result, &resetReply) != nil || !resetReply.Reset {
		t.Fatalf("an unknown index generation must reset: %+v %s", reset.Error, reset.Result)
	}
	for name, fields := range map[string]map[string]any{
		"no cursor":     {"root": root, "indexGeneration": open.Generation},
		"no generation": {"root": root, "cursor": 0},
		"a token":       {"root": root, "indexGeneration": open.Generation, "cursor": 0, "token": "1"},
	} {
		if got := sshIndexCode(sshIndexCall(t, h, "ssh.files.index.changes", fields)); got != "invalid_request" {
			t.Errorf("%s: %q", name, got)
		}
	}
}
