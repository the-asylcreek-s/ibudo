package remotefs

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"syscall"
	"testing"
	"time"
)

func call(t *testing.T, root, name, method string, offset int64, count int) ([]byte, string) {
	t.Helper()
	value := map[string]any{"method": method, "root": root, "path": name}
	if method == "fs.read" {
		value["offset"] = offset
		value["max_bytes"] = count
	}
	payload, err := json.Marshal(value)
	if err != nil {
		t.Fatal(err)
	}
	return executeForTest(payload)
}
func executeForTest(payload []byte) ([]byte, string) {
	return ExecuteContext(context.Background(), payload)
}

func TestListStatAndRead(t *testing.T) {
	root := t.TempDir()
	for name, text := range map[string]string{"z": "last", "a": "hello 世界", "B": "first", "binary": "a\x00b", "Icon\r": ""} {
		if err := os.WriteFile(root+"/"+name, []byte(text), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Mkdir(root+"/Zdir", 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("a", root+"/link"); err != nil {
		t.Fatal(err)
	}
	data, code := call(t, root, root, "fs.list", 0, 10)
	if code != "" {
		t.Fatal(code)
	}
	var list struct {
		Entries []Entry  `json:"entries"`
		Omitted []string `json:"omitted"`
	}
	if err := json.Unmarshal(data, &list); err != nil {
		t.Fatal(err)
	}
	if len(list.Omitted) != 1 || list.Omitted[0] != "Icon\r" {
		t.Fatalf("omitted: %q", list.Omitted)
	}
	names := []string{}
	for _, entry := range list.Entries {
		names = append(names, entry.Name)
	}
	if strings.Join(names, ",") != "Zdir,a,B,binary,link,z" {
		t.Fatal(names)
	}
	data, code = call(t, root, root+"/link", "fs.stat", 0, 10)
	if code != "" || !strings.Contains(string(data), `"kind":"symlink"`) {
		t.Fatalf("%s %s", data, code)
	}
	data, code = call(t, root, root+"/a", "fs.read", 0, 8)
	var read ReadResult
	if err := json.Unmarshal(data, &read); err != nil {
		t.Fatal(err, code)
	}
	if read.Text == nil || *read.Text != "hello " || read.IsBinary || !read.HasMore {
		t.Fatalf("%+v", read)
	}
	data, code = call(t, root, root+"/a", "fs.read", 6, 6)
	if code != "" || !strings.Contains(string(data), "世界") {
		t.Fatalf("%s %s", data, code)
	}
	data, code = call(t, root, root+"/binary", "fs.read", 0, 10)
	if code != "" || !strings.Contains(string(data), `"text":null,"isBinary":true`) {
		t.Fatalf("%s %s", data, code)
	}
	data, code = call(t, root, root+"/a", "fs.read", 100, 10)
	if code != "" || !strings.Contains(string(data), `"text":"","isBinary":false,"hasMore":false`) {
		t.Fatalf("%s %s", data, code)
	}
}
func TestInvalidRequestsAndTypedErrors(t *testing.T) {
	root := t.TempDir()
	if err := os.WriteFile(root+"/file", []byte("x"), 0600); err != nil {
		t.Fatal(err)
	}
	cases := []struct {
		name, method, want string
		offset             int64
		count              int
	}{
		{root + "/../outside", "fs.stat", "invalid_path", 0, 1},
		{root + "//file", "fs.stat", "invalid_path", 0, 1},
		{root + "/.", "fs.stat", "invalid_path", 0, 1},
		{root + "/missing", "fs.stat", "not_found", 0, 1},
		{root + "/file", "fs.list", "not_directory", 0, 1},
		{root, "fs.read", "is_directory", 0, 1},
		{root + "/file", "fs.read", "invalid_path", -1, 1},
		{root + "/file", "fs.read", "invalid_path", 0, 65537},
		{root + "/file", "fs.read", "invalid_path", 0, 0},
		{root + "/file", "fs.unknown", "unsupported_method", 0, 1},
	}
	for _, tc := range cases {
		_, code := call(t, root, tc.name, tc.method, tc.offset, tc.count)
		if code != tc.want {
			t.Errorf("%+v: %s", tc, code)
		}
	}
	for _, payload := range []string{`{}`, `{"method":"fs.read"}`, `{"method":"fs.stat"} {}`} {
		if _, code := executeForTest([]byte(payload)); code != "invalid_path" {
			t.Fatal(payload, code)
		}
	}
}
func TestSymlinksAndFIFONeverRead(t *testing.T) {
	root := t.TempDir()
	outside := t.TempDir()
	if err := os.WriteFile(outside+"/secret", []byte("secret"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside+"/secret", root+"/escape"); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Mkfifo(root+"/pipe", 0600); err != nil {
		t.Fatal(err)
	}
	done := make(chan bool, 1)
	go func() {
		for _, name := range []string{"escape", "pipe"} {
			data, code := call(t, root, root+"/"+name, "fs.read", 0, 10)
			if code != "invalid_path" || data != nil {
				t.Errorf("%s: %s %s", name, data, code)
			}
		}
		done <- true
	}()
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("special file blocked read")
	}
}
func listingOf(t *testing.T, root string) listing {
	t.Helper()
	data, code := call(t, root, root, "fs.list", 0, 1)
	if code != "" {
		t.Fatal(code)
	}
	var result listing
	if err := json.Unmarshal(data, &result); err != nil {
		t.Fatal(err)
	}
	return result
}

// A folder over the row limit lists its first rows, folders first, instead of failing.
func TestListingTruncatesAtTheRowLimit(t *testing.T) {
	root := t.TempDir()
	if err := os.Mkdir(root+"/zz-folder", 0700); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < maximumListedEntries+5; i++ {
		if err := os.WriteFile(fmt.Sprintf("%s/%05d", root, i), nil, 0600); err != nil {
			t.Fatal(err)
		}
	}
	result := listingOf(t, root)
	if !result.Truncated || len(result.Entries) != maximumListedEntries || result.Total != maximumListedEntries+6 {
		t.Fatalf("truncated=%v entries=%d total=%d", result.Truncated, len(result.Entries), result.Total)
	}
	if result.Entries[0].Name != "zz-folder" || result.Entries[0].Kind != "directory" || result.Entries[1].Name != "00000" {
		t.Fatalf("unexpected order: %v %v", result.Entries[0], result.Entries[1])
	}
	if result.Entries[1].Modified <= 0 {
		t.Fatal("entries must carry their modification time")
	}
}

func TestSmallListingIsNotTruncated(t *testing.T) {
	root := t.TempDir()
	if err := os.WriteFile(root+"/only", []byte("x"), 0600); err != nil {
		t.Fatal(err)
	}
	if result := listingOf(t, root); result.Truncated || len(result.Entries) != 1 || result.Total != 1 {
		t.Fatalf("%+v", result)
	}
}

func TestEscapingSymlinkDirectoryAndPermission(t *testing.T) {
	root := t.TempDir()
	outside := t.TempDir()
	if err := os.WriteFile(outside+"/secret", []byte("secret"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, root+"/escape"); err != nil {
		t.Fatal(err)
	}
	for _, method := range []string{"fs.stat", "fs.list", "fs.read"} {
		if _, code := call(t, root, root+"/escape/secret", method, 0, 10); code != "invalid_path" {
			t.Fatal(method, code)
		}
	}
	if os.Geteuid() == 0 {
		return
	}
	if err := os.WriteFile(root+"/locked", []byte("secret"), 0000); err != nil {
		t.Fatal(err)
	}
	if _, code := call(t, root, root+"/locked", "fs.read", 0, 10); code != "permission_denied" {
		t.Fatal(code)
	}
}

func TestListingPayloadBound(t *testing.T) {
	root := t.TempDir()
	for i := 0; i < maximumListedEntries; i++ {
		name := fmt.Sprintf("%s/%s%04d", root, strings.Repeat("\"", 245), i)
		if err := os.WriteFile(name, nil, 0600); err != nil {
			t.Fatal(err)
		}
	}
	data, code := call(t, root, root, "fs.list", 0, 1)
	if code != "" || len(data) > MaximumPayloadBytes {
		t.Fatalf("code %q, %d bytes", code, len(data))
	}
	var result listing
	if err := json.Unmarshal(data, &result); err != nil || !result.Truncated || len(result.Entries) == 0 || len(result.Entries) >= maximumListedEntries {
		t.Fatalf("expected a payload-bounded listing, got %d entries (%v)", len(result.Entries), err)
	}
}

func TestReadUTF8BoundariesAndLimit(t *testing.T) {
	root := t.TempDir()
	for name, content := range map[string]string{"unicode": "世a", "invalid": "\xff", "large": strings.Repeat("x", MaximumReadBytes+1)} {
		if err := os.WriteFile(root+"/"+name, []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if _, code := call(t, root, root+"/unicode", "fs.read", 0, 1); code != "unsupported_encoding" {
		t.Fatal(code)
	}
	data, code := call(t, root, root+"/invalid", "fs.read", 0, 10)
	if code != "" || !strings.Contains(string(data), `"isBinary":true`) {
		t.Fatalf("%s %s", data, code)
	}
	data, code = call(t, root, root+"/large", "fs.read", 0, MaximumReadBytes)
	var result ReadResult
	if err := json.Unmarshal(data, &result); err != nil {
		t.Fatal(err, code)
	}
	if result.Text == nil || len(*result.Text) != MaximumReadBytes || !result.HasMore {
		t.Fatal("read limit")
	}
}

func TestStrictRequestFieldsAndReadRange(t *testing.T) {
	root := t.TempDir()
	base, _ := json.Marshal(map[string]string{"method": "fs.stat", "root": root, "path": root})
	for _, suffix := range []string{`,"extra":true}`, `,"offset":0}`, `,"offset":null}`, `,"max_bytes":1}`, `,"method":"fs.stat"}`} {
		payload := append(append([]byte{}, base[:len(base)-1]...), []byte(suffix)...)
		if _, code := executeForTest(payload); code != "invalid_path" {
			t.Fatal(string(payload), code)
		}
	}
	if _, code := call(t, root, root, "fs.read", 9223372036854775807, 1); code != "invalid_path" {
		t.Fatal(code)
	}
}
