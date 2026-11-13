package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

func filesCall(t *testing.T, method string, payload any) (json.RawMessage, string) {
	t.Helper()
	data, _ := json.Marshal(payload)
	value, code := executeHostFiles(context.Background(), method, data, hostIdentity{"owner", "epoch"})
	encoded, _ := json.Marshal(value)
	return encoded, code
}
func TestHostFilesReadContainedSymlinkAndRevision(t *testing.T) {
	root := t.TempDir()
	file := filepath.Join(root, "hello.txt")
	if err := os.WriteFile(file, []byte("hello"), 0600); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(root, "link.txt")
	if err := os.Symlink(file, link); err != nil {
		t.Fatal(err)
	}
	req := map[string]any{"root": root, "path": link, "offset": 0, "max_bytes": 3, "encoding": "base64"}
	data, code := filesCall(t, "files.read", req)
	if code != "" {
		t.Fatalf("read: %s", code)
	}
	var chunk struct {
		Data     []byte
		Revision string
		HasMore  bool
	}
	if err := json.Unmarshal(data, &chunk); err != nil {
		t.Fatal(err)
	}
	if string(chunk.Data) != "hel" || !chunk.HasMore {
		t.Fatalf("%s", data)
	}
	if err := os.WriteFile(file, []byte("changed"), 0600); err != nil {
		t.Fatal(err)
	}
	req["offset"], req["expected_revision"] = 3, chunk.Revision
	if _, code = filesCall(t, "files.read", req); code != "file_changed" {
		t.Fatalf("revision: %s", code)
	}
	outside := filepath.Join(t.TempDir(), "secret")
	if err := os.WriteFile(outside, []byte("secret"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(link); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, link); err != nil {
		t.Fatal(err)
	}
	if _, code = filesCall(t, "files.stat", map[string]any{"root": root, "path": link}); code != "invalid_path" {
		t.Fatalf("escape: %s", code)
	}
}
func TestHostFilesListingAndSearchBounds(t *testing.T) {
	root := t.TempDir()
	for i := 0; i < 2100; i++ {
		if err := os.WriteFile(filepath.Join(root, fmt.Sprintf("file-%04d", i)), nil, 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Mkdir(filepath.Join(root, "node_modules"), 0700); err != nil {
		t.Fatal(err)
	}
	data, code := filesCall(t, "files.list", map[string]any{"root": root, "path": root})
	if code != "" {
		t.Fatal(code)
	}
	var listing struct {
		Entries []any
		Token   string
		Pages   int
	}
	_ = json.Unmarshal(data, &listing)
	for page := 0; page < listing.Pages; page++ {
		data, code = filesCall(t, "files.page", map[string]any{"root": root, "token": listing.Token, "page": page})
		if code != "" {
			t.Fatal(code)
		}
		var entries []any
		_ = json.Unmarshal(data, &entries)
		listing.Entries = append(listing.Entries, entries...)
	}
	if len(listing.Entries) != 2100 {
		t.Fatalf("entries %d", len(listing.Entries))
	}
	data, code = filesCall(t, "files.search", map[string]any{"root": root, "count": 12, "depth": 32, "milliseconds": 5000})
	if code != "" {
		t.Fatal(code)
	}
	var index struct {
		Token   string
		Pages   int
		Summary struct{ Reasons []string }
	}
	_ = json.Unmarshal(data, &index)
	if index.Pages != 1 || len(index.Summary.Reasons) != 1 || index.Summary.Reasons[0] != "recordCount" {
		t.Fatalf("%s", data)
	}
	data, code = filesCall(t, "files.page", map[string]any{"root": root, "token": index.Token, "page": 0})
	var records []any
	_ = json.Unmarshal(data, &records)
	if code != "" || len(records) != 12 {
		t.Fatalf("page %s %s", code, data)
	}
}
func TestHostFilesWatchReplaysBetweenConnections(t *testing.T) {
	root := t.TempDir()
	value, code := waitHostFiles(context.Background(), root, 0)
	if code != "" {
		t.Fatal(code)
	}
	data, _ := json.Marshal(value)
	var baseline struct{ After uint64 }
	_ = json.Unmarshal(data, &baseline)
	if baseline.After == 0 {
		t.Fatal("missing OS cursor")
	}
	if err := os.WriteFile(filepath.Join(root, "changed"), []byte("change"), 0600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	value, code = waitHostFiles(ctx, root, baseline.After)
	if code != "" {
		t.Fatal(code)
	}
	data, _ = json.Marshal(value)
	var next struct {
		After   uint64
		Changed bool
	}
	_ = json.Unmarshal(data, &next)
	if !next.Changed || next.After < baseline.After {
		t.Fatalf("%s", data)
	}
}

func TestHostFilesPreviewWatchFollowsContainedSymlink(t *testing.T) {
	root := t.TempDir()
	target := filepath.Join(root, "target.txt")
	link := filepath.Join(root, "link.txt")
	if err := os.WriteFile(target, []byte("before"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, link); err != nil {
		t.Fatal(err)
	}
	data, code := filesCall(t, "files.watch", map[string]any{"root": root, "path": link, "after": 0})
	if code != "" {
		t.Fatal(code)
	}
	var baseline struct{ After uint64 }
	_ = json.Unmarshal(data, &baseline)
	if err := os.WriteFile(target, []byte("after"), 0600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	payload, _ := json.Marshal(map[string]any{"root": root, "path": link, "after": baseline.After})
	result, code := executeHostFiles(ctx, "files.watch", payload, hostIdentity{"owner", "epoch"})
	if code != "" {
		t.Fatal(code)
	}
	data, _ = json.Marshal(result)
	var next struct{ Changed bool }
	_ = json.Unmarshal(data, &next)
	if !next.Changed {
		t.Fatalf("%s", data)
	}
}

func TestHostFilesListRejectsFIFOWithoutBlocking(t *testing.T) {
	root := t.TempDir()
	fifo := filepath.Join(root, "pipe")
	if err := syscall.Mkfifo(fifo, 0600); err != nil {
		t.Fatal(err)
	}
	done := make(chan string, 1)
	go func() {
		_, code := filesCall(t, "files.list", map[string]any{"root": root, "path": fifo})
		done <- code
	}()
	select {
	case code := <-done:
		if code != "not_directory" {
			t.Fatal(code)
		}
	case <-time.After(time.Second):
		t.Fatal("FIFO blocked filesystem listing")
	}
}
