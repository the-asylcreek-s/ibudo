package remotefs

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

func byteRead(t *testing.T, root, name string, offset int64, count int, revision string) (ByteReadResult, string) {
	t.Helper()
	value := map[string]any{"method": "fs.read", "root": root, "path": name, "offset": offset, "max_bytes": count, "encoding": "base64"}
	if revision != "" {
		value["expected_revision"] = revision
	}
	payload, err := json.Marshal(value)
	if err != nil {
		t.Fatal(err)
	}
	data, code := executeForTest(payload)
	var result ByteReadResult
	if code == "" {
		if err := json.Unmarshal(data, &result); err != nil {
			t.Fatal(err)
		}
		var object map[string]json.RawMessage
		err := json.Unmarshal(data, &object)
		if err != nil || len(object) != 7 {
			t.Fatalf("unexpected schema: %v", err)
		}
	}
	return result, code
}

func TestLargeByteReadIsHostOnly(t *testing.T) {
	content := bytes.Repeat([]byte{0xff}, 1<<20)
	root := t.TempDir()
	name := root + "/large"
	if err := os.WriteFile(name, content, 0600); err != nil {
		t.Fatal(err)
	}
	request := map[string]any{"method": "fs.read", "root": root, "path": name, "offset": 0, "max_bytes": len(content), "encoding": "base64"}
	payload, err := json.Marshal(request)
	if err != nil {
		t.Fatal(err)
	}
	data, code := LocalRead(payload)
	var result ByteReadResult
	if code != "" || len(data) > 2<<20 || json.Unmarshal(data, &result) != nil || !bytes.Equal(result.Data, content) {
		t.Fatalf("invalid host read: %s, %d encoded bytes, %d decoded bytes", code, len(data), len(result.Data))
	}
	if _, code := executeForTest(payload); code != "invalid_path" {
		t.Fatalf("helper accepted a large read: %q", code)
	}
	request["max_bytes"] = len(content) + 1
	payload, _ = json.Marshal(request)
	if _, code := LocalRead(payload); code != "invalid_path" {
		t.Fatalf("host accepted a read above 1 MiB: %q", code)
	}
	delete(request, "encoding")
	request["max_bytes"] = len(content)
	payload, _ = json.Marshal(request)
	if _, code := LocalRead(payload); code != "invalid_path" {
		t.Fatalf("host accepted a large text read: %q", code)
	}
}

func TestByteReadReassemblesAllBytesAcrossBoundedChunks(t *testing.T) {
	root := t.TempDir()
	content := make([]byte, MaximumReadBytes*3+257)
	for i := range content {
		content[i] = byte(i)
	}
	copy(content[MaximumReadBytes-1:], []byte("世界"))
	if err := os.WriteFile(root+"/data", content, 0600); err != nil {
		t.Fatal(err)
	}
	var assembled []byte
	revision := ""
	for {
		chunk, code := byteRead(t, root, root+"/data", int64(len(assembled)), MaximumReadBytes, revision)
		if code != "" {
			t.Fatal(code)
		}
		if chunk.Encoding != "base64" || chunk.Size != int64(len(content)) || len(chunk.Data) > MaximumReadBytes || !validRevision(chunk.Revision) {
			t.Fatal("invalid chunk metadata")
		}
		if revision != "" && chunk.Revision != revision {
			t.Fatal("revision changed without mutation")
		}
		revision = chunk.Revision
		assembled = append(assembled, chunk.Data...)
		if !chunk.HasMore {
			break
		}
	}
	if !bytes.Equal(assembled, content) {
		t.Fatal("byte stream was altered")
	}
}

func TestByteReadPreservesPartialUTF8AndEmptyFiles(t *testing.T) {
	root := t.TempDir()
	if err := os.WriteFile(root+"/unicode", []byte("世"), 0600); err != nil {
		t.Fatal(err)
	}
	chunk, code := byteRead(t, root, root+"/unicode", 0, 1, "")
	if code != "" || !bytes.Equal(chunk.Data, []byte{0xe4}) || !chunk.HasMore {
		t.Fatalf("partial UTF8 rejected: %s", code)
	}
	if err := os.WriteFile(root+"/empty", nil, 0600); err != nil {
		t.Fatal(err)
	}
	chunk, code = byteRead(t, root, root+"/empty", 0, 1, "")
	if code != "" || chunk.Data == nil || len(chunk.Data) != 0 || chunk.HasMore {
		t.Fatalf("empty read: %s", code)
	}
}

func TestByteReadReportsOnlyTheOwnerExecuteBitWhenAsked(t *testing.T) {
	t.Parallel()
	root := realTempDir(t)
	name := filepath.Join(root, "script")
	if err := os.WriteFile(name, []byte("#!"), 0600); err != nil {
		t.Fatal(err)
	}
	for mode, want := range map[os.FileMode]bool{0700: true, 0611: false} {
		if err := os.Chmod(name, mode); err != nil {
			t.Fatal(err)
		}
		payload, _ := json.Marshal(map[string]any{"method": "fs.read", "root": root, "path": name, "offset": 0, "max_bytes": 1, "encoding": "base64", "executable": true})
		data, code := executeForTest(payload)
		var result ByteReadResult
		if code != "" || json.Unmarshal(data, &result) != nil || result.Executable != want {
			t.Errorf("%v: executable %v, code %q", mode, result.Executable, code)
		}
		// byteRead does not ask, and fails on a field v0.5.0 viewers do not know.
		if _, code := byteRead(t, root, name, 0, 1, ""); code != "" {
			t.Errorf("%v: code %q", mode, code)
		}
	}
}

func TestByteReadRejectsModifiedOrReplacedFileRevision(t *testing.T) {
	for _, replacement := range []bool{false, true} {
		t.Run(map[bool]string{false: "modified", true: "replaced"}[replacement], func(t *testing.T) {
			root := t.TempDir()
			name := root + "/file"
			if err := os.WriteFile(name, []byte("original"), 0600); err != nil {
				t.Fatal(err)
			}
			old, err := os.Stat(name)
			if err != nil {
				t.Fatal(err)
			}
			first, code := byteRead(t, root, name, 0, 4, "")
			if code != "" {
				t.Fatal(code)
			}
			if replacement {
				if err := os.WriteFile(root+"/replacement", []byte("mutated!"), 0600); err != nil {
					t.Fatal(err)
				}
				if err := os.Rename(root+"/replacement", name); err != nil {
					t.Fatal(err)
				}
			} else {
				rewriteUntilChangeTimeMoves(t, name, []byte("mutated!"), old)
			}
			if err := os.Chtimes(name, old.ModTime(), old.ModTime()); err != nil {
				t.Fatal(err)
			}
			if _, code = byteRead(t, root, name, 4, 4, first.Revision); code != "file_changed" {
				t.Fatalf("wanted file_changed, got %s", code)
			}
		})
	}
}

// rewriteUntilChangeTimeMoves overwrites name in place. Linux before 6.13 stamps ctime from a coarse
// clock tick, so a rewrite within the tick of the file's creation leaves ctime, and so the revision,
// unchanged; no stat-based check can see that edit, so the test waits for the next tick.
func rewriteUntilChangeTimeMoves(t *testing.T, name string, data []byte, original os.FileInfo) {
	t.Helper()
	originalSeconds, originalNanos := changeTime(original.Sys().(*syscall.Stat_t))
	deadline := time.Now().Add(time.Second)
	for {
		if err := os.WriteFile(name, data, 0600); err != nil {
			t.Fatal(err)
		}
		info, err := os.Stat(name)
		if err != nil {
			t.Fatal(err)
		}
		if seconds, nanos := changeTime(info.Sys().(*syscall.Stat_t)); seconds != originalSeconds || nanos != originalNanos {
			return
		}
		if time.Now().After(deadline) {
			t.Fatal("ctime did not advance within a second")
		}
		time.Sleep(2 * time.Millisecond)
	}
}

func TestByteReadRejectsUnsafePathsAndInvalidRevisionRequests(t *testing.T) {
	root := t.TempDir()
	if err := os.WriteFile(root+"/file", []byte("abc"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("file", root+"/link"); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Mkfifo(root+"/fifo", 0600); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"link", "fifo"} {
		if _, code := byteRead(t, root, root+"/"+name, 0, 1, ""); code != "invalid_path" {
			t.Fatalf("unsafe %s: %s", name, code)
		}
	}
	for _, revision := range []string{"", "abc", strings.Repeat("F", 64), strings.Repeat("a", 65)} {
		if _, code := byteRead(t, root, root+"/file", 1, 1, revision); code != "invalid_path" {
			t.Fatalf("invalid revision accepted: %s", code)
		}
	}
	if _, code := byteRead(t, root, root+"/file", 0, MaximumReadBytes+1, ""); code != "invalid_path" {
		t.Fatal("oversized read accepted")
	}
	base, _ := json.Marshal(map[string]any{"method": "fs.read", "root": root, "path": root + "/file", "offset": 0, "max_bytes": 1})
	for _, extra := range []string{`,"encoding":null}`, `,"encoding":"hex"}`, `,"expected_revision":null}`, `,"expected_revision":"` + strings.Repeat("a", 64) + `"}`, `,"encoding":"base64","encoding":"base64"}`, `,"executable":true}`} {
		payload := append(append([]byte{}, base[:len(base)-1]...), []byte(extra)...)
		if _, code := executeForTest(payload); code != "invalid_path" {
			t.Fatalf("invalid shape accepted: %s", code)
		}
	}
}
