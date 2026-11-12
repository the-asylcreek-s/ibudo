package main

import (
	"encoding/json"
	"sync"
	"testing"
	"time"

	"ibudo-remote/sshclient"
)

func TestSSHToolCommentClaimDoesNotTransferBetweenViewers(t *testing.T) {
	address := sshclient.ToolSessionAddress{RemoteCapabilitySessionID: "session", PaneContentID: "terminal", ConnectionGeneration: "generation"}
	bridge := newSSHToolBridge(&sshclient.Client{}, address)
	defer bridge.close()
	payload, _ := json.Marshal(map[string]any{
		"method":  "tool.nvim.comment",
		"address": map[string]any{"remoteCapabilitySessionID": "session", "paneContentID": "terminal", "connectionGeneration": "generation", "toolKind": "nvim", "toolInstanceID": "instance", "toolGeneration": 1},
		"comment": map[string]any{"comment_id": "comment", "path": "/file", "start_line": 1, "end_line": 1, "selected_text": "text", "comment_text": "note"},
	})
	frame := sshclient.Frame{Channel: sshclient.RemoteToolChannel, RequestID: "request", MessageKind: "request", Payload: payload}
	if err := bridge.accept(frame); err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	results := make(chan string, 2)
	for _, owner := range []string{"viewer-one", "viewer-two"} {
		wg.Add(1)
		go func(owner string) { defer wg.Done(); _, code := bridge.claim("request", owner); results <- code }(owner)
	}
	wg.Wait()
	close(results)
	claimed, denied := 0, 0
	for code := range results {
		switch code {
		case "":
			claimed++
		case "already_claimed":
			denied++
		default:
			t.Fatal(code)
		}
	}
	if claimed != 1 || denied != 1 {
		t.Fatal(claimed, denied)
	}
	read, code := bridge.read()
	if code != "" || len(read.Comments) != 0 {
		t.Fatal("claimed request offered for redelivery", read, code)
	}
	bridge.mu.Lock()
	bridge.comments["request"].expires = time.Now().Add(-time.Second)
	bridge.mu.Unlock()
	if _, code := bridge.claim("request", "viewer-three"); code != "missing_operation" {
		t.Fatal("expired claim reassigned", code)
	}
}

func TestSSHToolReadPreservesOriginalSnapshotFreshness(t *testing.T) {
	address := sshclient.ToolSessionAddress{RemoteCapabilitySessionID: "session", PaneContentID: "terminal", ConnectionGeneration: "generation"}
	bridge := newSSHToolBridge(&sshclient.Client{}, address)
	defer bridge.close()
	payload, _ := json.Marshal(map[string]any{"method": "tool.snapshot", "address": address, "revision": 1, "registrations": []any{}})
	frame := sshclient.Frame{Channel: sshclient.RemoteToolChannel, MessageKind: "event", Payload: payload}
	if err := bridge.accept(frame); err != nil {
		t.Fatal(err)
	}
	original := time.Now().Add(-20 * time.Second)
	bridge.mu.Lock()
	bridge.receivedAt = original
	bridge.mu.Unlock()
	if err := bridge.accept(frame); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		read, code := bridge.read()
		if code != "" || read.SnapshotReceivedAt == nil || *read.SnapshotReceivedAt != original.UnixMilli() || read.SnapshotAgeMilliseconds == nil || *read.SnapshotAgeMilliseconds < 20000 {
			t.Fatal("cached snapshot revived by replay or read", read, code)
		}
	}
}

func TestSSHToolRepeatedClaimRetainsOriginalDeadline(t *testing.T) {
	bridge := newSSHToolBridge(&sshclient.Client{}, sshclient.ToolSessionAddress{})
	defer bridge.close()
	deadline := time.Now().Add(2 * time.Second)
	bridge.comments["request"] = &sshToolComment{
		frame: sshclient.Frame{RequestID: "request"}, expires: deadline,
	}
	for i := 0; i < 2; i++ {
		claim, code := bridge.claim("request", "viewer")
		if code != "" || claim.RequestID != "request" || claim.ExpiresAt != deadline.UnixMilli() || claim.RemainingMilliseconds <= 0 || claim.RemainingMilliseconds > 2000 {
			t.Fatal("claim changed original deadline", claim, code)
		}
	}
}
