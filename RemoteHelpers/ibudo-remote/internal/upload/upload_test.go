package upload

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

const testID = "12345678-1234-1234-1234-123456789abc"

func header(dir, name, policy string, size int64) Header {
	return Header{testID, dir, name, &size, policy, false}
}
func frame(value any) []byte { data, _ := json.Marshal(value); return append(data, '\n') }
func stream(h Header, data []byte) []byte {
	digest := sha256.Sum256(data)
	result := append(frame(h), data...)
	return append(result, frame(Commit{"commit", h.OperationID, hex.EncodeToString(digest[:])})...)
}
func execute(t *testing.T, h Header, data []byte) Reply {
	t.Helper()
	var output bytes.Buffer
	if err := Run(context.Background(), bytes.NewReader(stream(h, data)), &output); err != nil {
		t.Fatal(err, output.String())
	}
	decoder := json.NewDecoder(&output)
	var ready, result Reply
	if decoder.Decode(&ready) != nil || ready.Type != "ready" || ready.OperationID != h.OperationID {
		t.Fatalf("bad ready: %+v", ready)
	}
	if decoder.Decode(&result) != nil || result.Type != "result" || result.OperationID != h.OperationID {
		t.Fatalf("bad result: %+v", result)
	}
	if decoder.Decode(new(any)) != io.EOF {
		t.Fatal("extra output")
	}
	return result
}
func noPartials(t *testing.T, dir string) {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), ".ibudo-upload-") {
			t.Fatal("partial leaked:", entry.Name())
		}
	}
}
func TestExactBytesAndNames(t *testing.T) {
	for _, name := range []string{"empty", `spaces ' " 日本語.bin`, strings.Repeat("é", 127) + "x"} {
		for _, data := range [][]byte{nil, bytes.Repeat([]byte{0, 255, 10, 13, 1}, 30000)} {
			dir := t.TempDir()
			result := execute(t, header(dir, name, "keepBoth", int64(len(data))), data)
			actual, err := os.ReadFile(result.Path)
			if err != nil || !bytes.Equal(actual, data) {
				t.Fatal("bytes mismatch", err)
			}
			info, _ := os.Stat(result.Path)
			if info.Mode().Perm() != 0600 {
				t.Fatal("not private")
			}
			if result.Bytes != int64(len(data)) || result.Basename != name || result.Outcome != "uploaded" {
				t.Fatalf("%+v", result)
			}
			noPartials(t, dir)
		}
	}
}
func TestExecutableUploadKeepsOwnerExecute(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	h := header(dir, "run.sh", "keepBoth", 2)
	h.Executable = true
	if reply := execute(t, h, []byte("#!")); reply.Outcome != "uploaded" {
		t.Fatalf("%+v", reply)
	}
	if info, err := os.Stat(filepath.Join(dir, "run.sh")); err != nil || info.Mode().Perm() != 0700 {
		t.Fatal(info, err)
	}
}

func TestInvalidHeaders(t *testing.T) {
	cases := map[string]func(*Header){
		"id": func(h *Header) { h.OperationID = "bad" }, "relative": func(h *Header) { h.Destination = "relative" },
		"nulpath": func(h *Header) { h.Destination = "/abc\x00" }, "negative": func(h *Header) { n := int64(-1); h.ExpectedSize = &n },
		"slash": func(h *Header) { h.Basename = "a/b" }, "dot": func(h *Header) { h.Basename = "." }, "dotdot": func(h *Header) { h.Basename = ".." },
	}
	for name, mutate := range cases {
		t.Run(name, func(t *testing.T) {
			dir := t.TempDir()
			h := header(dir, "file", "keepBoth", 0)
			mutate(&h)
			var out bytes.Buffer
			if err := Run(context.Background(), bytes.NewReader(frame(h)), &out); err == nil {
				t.Fatal("accepted")
			}
			if !strings.Contains(out.String(), `"code":"invalid_header"`) || strings.Contains(out.String(), `"type":"ready"`) {
				t.Fatal(out.String())
			}
			noPartials(t, dir)
		})
	}
	for _, data := range [][]byte{bytes.Repeat([]byte("x"), MaxFrameBytes+1), []byte("{}"), []byte("{} {}\n"), []byte("{\"basename\":\"\xff\"}\n")} {
		var out bytes.Buffer
		if Run(context.Background(), bytes.NewReader(data), &out) == nil {
			t.Fatal("invalid frame accepted")
		}
	}
}
func TestInterruptedAndInvalidCommitPreserveOriginal(t *testing.T) {
	for _, kind := range []string{"truncated", "missing", "wrongID", "wrongType", "checksum", "oversize", "noNewline"} {
		t.Run(kind, func(t *testing.T) {
			dir := t.TempDir()
			path := filepath.Join(dir, "file")
			os.WriteFile(path, []byte("original"), 0600)
			h := header(dir, "file", "replace", 3)
			data := append(frame(h), []byte("new")...)
			digest := sha256.Sum256([]byte("new"))
			commit := Commit{"commit", testID, hex.EncodeToString(digest[:])}
			switch kind {
			case "truncated":
				data = data[:len(data)-1]
			case "wrongID":
				commit.OperationID = "12345678-1234-1234-1234-123456789abd"
				data = append(data, frame(commit)...)
			case "wrongType":
				commit.Type = "abort"
				data = append(data, frame(commit)...)
			case "checksum":
				commit.SHA256 = strings.Repeat("0", 64)
				data = append(data, frame(commit)...)
			case "oversize":
				data = append(data, bytes.Repeat([]byte("x"), MaxFrameBytes+1)...)
			case "noNewline":
				data = append(data, bytes.TrimSuffix(frame(commit), []byte("\n"))...)
			}
			var out bytes.Buffer
			if Run(context.Background(), bytes.NewReader(data), &out) == nil {
				t.Fatal("accepted")
			}
			actual, _ := os.ReadFile(path)
			if string(actual) != "original" {
				t.Fatal("original changed")
			}
			noPartials(t, dir)
		})
	}
}
func TestCollisionPoliciesAndNodeKinds(t *testing.T) {
	for _, policy := range []string{"keepBoth", "skip", "replace"} {
		for _, kind := range []string{"file", "directory", "symlink", "dangling"} {
			t.Run(policy+kind, func(t *testing.T) {
				dir := t.TempDir()
				target := filepath.Join(t.TempDir(), "target")
				os.WriteFile(target, []byte("outside"), 0600)
				path := filepath.Join(dir, "file.txt")
				switch kind {
				case "file":
					os.WriteFile(path, []byte("original"), 0600)
				case "directory":
					os.Mkdir(path, 0700)
				case "symlink":
					os.Symlink(target, path)
				case "dangling":
					os.Symlink(target+"missing", path)
				}
				h := header(dir, "file.txt", policy, 3)
				if policy == "replace" && kind == "directory" {
					var out bytes.Buffer
					if Run(context.Background(), bytes.NewReader(stream(h, []byte("new"))), &out) == nil {
						t.Fatal("replaced directory")
					}
					noPartials(t, dir)
					return
				}
				result := execute(t, h, []byte("new"))
				if policy == "skip" {
					if result.Outcome != "skipped" {
						t.Fatal(result)
					}
				} else {
					actual, _ := os.ReadFile(result.Path)
					if string(actual) != "new" {
						t.Fatal("not published")
					}
				}
				if policy == "keepBoth" && result.Basename != "file (1).txt" {
					t.Fatal(result)
				}
				actual, _ := os.ReadFile(target)
				if string(actual) != "outside" {
					t.Fatal("symlink target changed")
				}
				if policy != "replace" {
					info, _ := os.Lstat(path)
					if kind == "file" {
						actual, _ := os.ReadFile(path)
						if string(actual) != "original" {
							t.Fatal("original changed")
						}
					} else if kind == "directory" && !info.IsDir() {
						t.Fatal("directory changed")
					} else if strings.Contains(kind, "link") && info.Mode()&os.ModeSymlink == 0 {
						t.Fatal("symlink changed")
					}
				}
				noPartials(t, dir)
			})
		}
	}
}
func TestConcurrentKeepBothAndSkip(t *testing.T) {
	for _, policy := range []string{"keepBoth", "skip"} {
		t.Run(policy, func(t *testing.T) {
			dir := t.TempDir()
			const count = 12
			var wg sync.WaitGroup
			results := make(chan Reply, count)
			for i := 0; i < count; i++ {
				wg.Go(func() { results <- execute(t, header(dir, "file", policy, 4), []byte("data")) })
			}
			wg.Wait()
			close(results)
			names := map[string]bool{}
			uploaded := 0
			for result := range results {
				if result.Outcome == "uploaded" {
					if names[result.Basename] {
						t.Fatal("duplicate publication")
					}
					names[result.Basename] = true
					uploaded++
				}
			}
			expected := count
			if policy == "skip" {
				expected = 1
			}
			if uploaded != expected {
				t.Fatal(uploaded)
			}
			noPartials(t, dir)
		})
	}
}
func TestReadyIsPrivateAndCancelCleans(t *testing.T) {
	dir := t.TempDir()
	reader, writer := io.Pipe()
	outReader, outWriter := io.Pipe()
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- Run(ctx, reader, outWriter); outWriter.Close() }()
	go writer.Write(frame(header(dir, "file", "replace", 3)))
	var ready Reply
	if json.NewDecoder(outReader).Decode(&ready) != nil || ready.Type != "ready" {
		t.Fatal("no ready")
	}
	entries, _ := os.ReadDir(dir)
	if len(entries) != 1 || !strings.HasPrefix(entries[0].Name(), ".ibudo-upload-") {
		t.Fatal(entries)
	}
	if _, err := os.Stat(filepath.Join(dir, "file")); !os.IsNotExist(err) {
		t.Fatal("visible before commit")
	}
	cancel()
	writer.Close()
	io.Copy(io.Discard, outReader)
	if <-done == nil {
		t.Fatal("cancel accepted")
	}
	noPartials(t, dir)
}
func TestLongNameCollisionAndHome(t *testing.T) {
	dir := t.TempDir()
	name := strings.Repeat("é", 125) + ".txt"
	os.WriteFile(filepath.Join(dir, name), nil, 0600)
	result := execute(t, header(dir, name, "keepBoth", 0), nil)
	if !validName(result.Basename) || result.Basename == name {
		t.Fatal(result)
	}
	var out bytes.Buffer
	if Home(&out, dir) != nil {
		t.Fatal("home failed")
	}
	var value map[string]string
	if json.Unmarshal(out.Bytes(), &value) != nil || value["home"] != dir {
		t.Fatal(out.String())
	}
	if Home(io.Discard, "relative") == nil {
		t.Fatal("accepted relative home")
	}
}

type loseAckWriter struct{ writes int }

func (w *loseAckWriter) Write(data []byte) (int, error) {
	w.writes++
	if w.writes > 1 {
		return 0, io.ErrClosedPipe
	}
	return len(data), nil
}
func TestLostAcknowledgementKeepsCommittedFile(t *testing.T) {
	dir := t.TempDir()
	h := header(dir, "file", "replace", 3)
	if err := Run(context.Background(), bytes.NewReader(stream(h, []byte("new"))), &loseAckWriter{}); err == nil || err.Error() != "response_failed" {
		t.Fatal(err)
	}
	actual, _ := os.ReadFile(filepath.Join(dir, "file"))
	if string(actual) != "new" {
		t.Fatal("committed file lost")
	}
	noPartials(t, dir)
}
func TestConcurrentReplacePublishesWholeFile(t *testing.T) {
	dir := t.TempDir()
	var wg sync.WaitGroup
	for i := 0; i < 12; i++ {
		wg.Go(func() {
			data := bytes.Repeat([]byte{byte(i)}, 128*1024)
			execute(t, header(dir, "file", "replace", int64(len(data))), data)
		})
	}
	wg.Wait()
	actual, err := os.ReadFile(filepath.Join(dir, "file"))
	if err != nil || len(actual) != 128*1024 {
		t.Fatal("incomplete replacement", err)
	}
	if !bytes.Equal(actual, bytes.Repeat(actual[:1], len(actual))) {
		t.Fatal("mixed replacement")
	}
	noPartials(t, dir)
}

func TestNoncanonicalDestinationsAreRejectedBeforeOpening(t *testing.T) {
	base := t.TempDir()
	selected := filepath.Join(base, "selected")
	actual := filepath.Join(base, "actual")
	if err := os.Mkdir(selected, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(actual, "child"), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(actual, "child"), filepath.Join(selected, "link")); err != nil {
		t.Fatal(err)
	}
	for _, destination := range []string{selected + "/link/..", selected + "/.", selected + "//", selected + "/"} {
		t.Run(destination, func(t *testing.T) {
			var output bytes.Buffer
			h := header(destination, "file", "keepBoth", 3)
			if err := Run(context.Background(), bytes.NewReader(stream(h, []byte("new"))), &output); err == nil {
				t.Fatal("accepted noncanonical destination")
			}
			var reply Reply
			if err := json.Unmarshal(output.Bytes(), &reply); err != nil || reply.Type != "error" || reply.Code != "invalid_header" {
				t.Fatalf("unexpected reply: %s", output.String())
			}
			for _, directory := range []string{selected, actual} {
				if _, err := os.Lstat(filepath.Join(directory, "file")); !os.IsNotExist(err) {
					t.Fatalf("published into %s: %v", directory, err)
				}
				noPartials(t, directory)
			}
		})
	}
}
