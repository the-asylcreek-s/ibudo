package remotegit

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

func conflictFixture(t *testing.T) (*Service, Repository) {
	t.Helper()
	root := fixture(t)
	git(t, root, "init", "-b", "main")
	git(t, root, "config", "user.name", "Test")
	git(t, root, "config", "user.email", "test@example.invalid")
	write := func(s string) {
		if err := os.WriteFile(filepath.Join(root, "file"), []byte(s), 0755); err != nil {
			t.Fatal(err)
		}
	}
	write("base\n")
	git(t, root, "add", "file")
	git(t, root, "commit", "-m", "base")
	git(t, root, "checkout", "-b", "other")
	write("incoming\n")
	git(t, root, "commit", "-am", "incoming")
	git(t, root, "checkout", "main")
	write("current\n")
	git(t, root, "commit", "-am", "current")
	if exec.Command("git", "-C", root, "merge", "other").Run() == nil {
		t.Fatal("expected conflict")
	}

	s := newTestService()
	r := s.discover(context.Background(), root)
	if len(r.Repositories) != 1 {
		t.Fatal(r)
	}
	return s, r.Repositories[0]
}
func conflictCall(t *testing.T, s *Service, b Repository, method string, write *conflictWriteRequest) (Result, conflictCapture, int) {
	t.Helper()
	r := Request{Method: method, Repository: b.Token, Root: b.Root, Path: "file", TimeoutMS: 30000, StdoutLimit: 16 * 1024 * 1024}
	var input *os.File
	if write != nil {
		data, _ := json.Marshal(write)
		r.InputBytes = int64(len(data))
		var err error
		input, err = os.CreateTemp(t.TempDir(), "input")
		if err != nil {
			t.Fatal(err)
		}
		defer input.Close()
		input.Write(data)
		input.Seek(0, 0)
	}
	var out []byte
	chunks := 0
	started := false
	result := s.Execute(context.Background(), r, input, func(e Event) error {
		switch e.Kind {
		case "started":
			if started {
				t.Fatal("duplicate started")
			}
			started = true
		case "stdout", "stderr":
			if !started {
				t.Fatal("output before started")
			}
		}
		if e.Kind == "stdout" {
			if len(e.Data) > ChunkBytes {
				t.Fatal("oversized chunk")
			}
			out = append(out, e.Data...)
			chunks++
		}
		return nil
	})
	if result.DidStart != started {
		t.Fatalf("started/result mismatch: %v %+v", started, result)
	}
	var capture conflictCapture
	if len(out) > 0 {
		if err := json.Unmarshal(out, &capture); err != nil {
			t.Fatal(err)
		}
	}
	return result, capture, chunks
}
func TestConflictReplaceStageAndRecovery(t *testing.T) {
	t.Parallel()
	s, b := conflictFixture(t)
	result, capture, _ := conflictCall(t, s, b, "git.conflictRead", nil)
	if result.ExitCode != 0 {
		t.Fatal(result)
	}
	result, _, _ = conflictCall(t, s, b, "git.conflictStage", &conflictWriteRequest{Expected: capture})
	if result.Code != "conflict_unsupported" {
		t.Fatal(result)
	}
	replacement := []byte("resolved\r\nno final newline")
	result, after, _ := conflictCall(t, s, b, "git.replace", &conflictWriteRequest{capture, &replacement})
	if result.ExitCode != 0 || !bytes.Equal(after.Data, replacement) {
		t.Fatal(result)
	}
	info, _ := os.Stat(filepath.Join(b.Root, "file"))
	if info.Mode().Perm() != 0755 {
		t.Fatal(info.Mode())
	}
	files, err := os.ReadDir(filepath.Join(b.Root, ".git", "ibudo-conflict-recovery"))
	if err != nil || len(files) != 2 {
		t.Fatal(files, err)
	}
	for _, file := range files {
		info, _ := file.Info()
		if info.Mode().Perm() != 0600 {
			t.Fatal(info.Mode())
		}
	}
	result, _, _ = conflictCall(t, s, b, "git.replace", &conflictWriteRequest{capture, &replacement})
	if result.Code != "conflict_stale" {
		t.Fatal(result)
	}
	result, _, _ = conflictCall(t, s, b, "git.conflictStage", &conflictWriteRequest{Expected: after})
	if result.ExitCode != 0 {
		t.Fatal(result)
	}
	git(t, b.Root, "diff", "--cached", "--exit-code", "--quiet", "--", "nonexistent")
	out, err := exec.Command("git", "-C", b.Root, "ls-files", "-u").Output()
	if err != nil || len(out) != 0 {
		t.Fatal(string(out), err)
	}
}
func TestConflictLargePayloadAndStaleFile(t *testing.T) {
	t.Parallel()
	s, b := conflictFixture(t)
	_, capture, _ := conflictCall(t, s, b, "git.conflictRead", nil)
	replacement := bytes.Repeat([]byte("x"), 2*1024*1024)
	result, after, chunks := conflictCall(t, s, b, "git.replace", &conflictWriteRequest{capture, &replacement})
	if result.ExitCode != 0 || chunks < 2 || !bytes.Equal(after.Data, replacement) {
		t.Fatal(result, chunks)
	}
	os.WriteFile(filepath.Join(b.Root, "file"), []byte("external\n"), 0755)
	result, _, _ = conflictCall(t, s, b, "git.conflictStage", &conflictWriteRequest{Expected: after})
	if result.Code != "conflict_stale" {
		t.Fatal(result)
	}
}
func TestConflictUnsafeFiles(t *testing.T) {
	t.Parallel()
	for _, kind := range []string{"symlink", "hardlink", "readonly", "binary"} {
		t.Run(kind, func(t *testing.T) {
			s, b := conflictFixture(t)
			path := filepath.Join(b.Root, "file")
			switch kind {
			case "symlink":
				os.Rename(path, path+".real")
				os.Symlink("file.real", path)
			case "hardlink":
				os.Link(path, path+".link")
			case "readonly":
				os.Chmod(path, 0444)
			case "binary":
				os.WriteFile(path, []byte{0, 255}, 0644)
			}
			result, _, _ := conflictCall(t, s, b, "git.conflictRead", nil)
			if result.Code != "conflict_unsupported" {
				t.Fatal(result)
			}
		})
	}
	s, b := conflictFixture(t)
	for _, path := range []string{"../file", "/file", "./file", ""} {
		r := s.Execute(context.Background(), Request{Method: "git.conflictRead", Repository: b.Token, Root: b.Root, Path: path, TimeoutMS: 30000}, nil, func(Event) error { return nil })
		if r.Code != "conflict_unsupported" {
			t.Fatal(path, r)
		}
	}
}

func TestConflictExternalSaveAfterPublicationIsUncertain(t *testing.T) {
	t.Parallel()
	s, b := conflictFixture(t)
	_, capture, _ := conflictCall(t, s, b, "git.conflictRead", nil)
	s.conflictAfterReplace = func() {
		if err := os.WriteFile(filepath.Join(b.Root, "file"), []byte("external save"), 0755); err != nil {
			t.Fatal(err)
		}
	}
	replacement := []byte("resolved")
	result, _, _ := conflictCall(t, s, b, "git.replace", &conflictWriteRequest{capture, &replacement})
	if result.Code != "conflict_uncertain" {
		t.Fatal(result)
	}
}
func TestConflictMetadataChangeAfterPublicationIsUncertain(t *testing.T) {
	t.Parallel()
	for _, kind := range []string{"same-bytes", "chmod", "xattr"} {
		t.Run(kind, func(t *testing.T) {
			s, b := conflictFixture(t)
			result, capture, _ := conflictCall(t, s, b, "git.conflictRead", nil)
			if result.ExitCode != 0 {
				t.Fatal(result)
			}
			replacement := []byte("resolved")
			s.conflictAfterReplace = func() {
				path := filepath.Join(b.Root, "file")
				var err error
				switch kind {
				case "same-bytes":
					err = os.WriteFile(path, replacement, 0755)
				case "chmod":
					err = os.Chmod(path, 0644)
				case "xattr":
					var file *os.File
					file, err = os.Open(path)
					if err == nil {
						_, err = conflictXattrCall(file, "set", "user.ibudo-external", []byte("changed"))
						file.Close()
					}
				}
				if err != nil {
					t.Fatal(err)
				}
			}
			result, _, _ = conflictCall(t, s, b, "git.replace", &conflictWriteRequest{capture, &replacement})
			if result.Code != "conflict_uncertain" {
				t.Fatal(result)
			}
		})
	}
}

func TestConflictXattrsPreservedAndChangesStale(t *testing.T) {
	t.Parallel()
	s, b := conflictFixture(t)
	path := filepath.Join(b.Root, "file")
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = conflictXattrCall(f, "set", "user.ibudo-test", []byte("metadata")); err != nil {
		f.Close()
		t.Skipf("filesystem xattrs unavailable: %v", err)
	}
	f.Close()
	result, capture, _ := conflictCall(t, s, b, "git.conflictRead", nil)
	if result.ExitCode != 0 {
		t.Fatal(result)
	}
	replacement := []byte("resolved")
	result, after, _ := conflictCall(t, s, b, "git.replace", &conflictWriteRequest{capture, &replacement})
	if result.ExitCode != 0 {
		t.Fatal(result)
	}
	f, _ = os.Open(path)
	attrs, err := conflictXattrs(f)
	if err != nil || string(attrs["user.ibudo-test"]) != "metadata" {
		t.Fatal(attrs, err)
	}
	conflictXattrCall(f, "set", "user.ibudo-test", []byte("changed"))
	f.Close()
	result, _, _ = conflictCall(t, s, b, "git.conflictStage", &conflictWriteRequest{Expected: after})
	if result.Code != "conflict_stale" {
		t.Fatal(result)
	}
}
func TestConflictOperationChangesStale(t *testing.T) {
	t.Parallel()
	s, b := conflictFixture(t)
	_, capture, _ := conflictCall(t, s, b, "git.conflictRead", nil)
	os.WriteFile(filepath.Join(b.Root, ".git", "ORIG_HEAD"), []byte("changed\n"), 0600)
	replacement := []byte("resolved")
	result, _, _ := conflictCall(t, s, b, "git.replace", &conflictWriteRequest{capture, &replacement})
	if result.Code != "conflict_stale" {
		t.Fatal(result)
	}
}
func TestConflictMarkerValidation(t *testing.T) {
	t.Parallel()
	for _, data := range []string{"<<<<<<< ours\na\n=======\nb\n>>>>>>> theirs\n", "<<<<<<< ours\na\n||||||| base\nc\n=======\nb\n>>>>>>> theirs"} {
		if !validConflictMarkers([]byte(data), 7, false) || validConflictMarkers([]byte(data), 7, true) {
			t.Fatal(data)
		}
	}
	for _, data := range []string{"<<<<<<< ours\na\n", "=======\n", "<<<<<<<bad\n=======\n>>>>>>> ok", "<<<<<<< a\n=======\n<<<<<<< b\n>>>>>>> c\n"} {
		if validConflictMarkers([]byte(data), 7, false) {
			t.Fatal(data)
		}
	}
}

func TestConflictMarkerAttributeWidth(t *testing.T) {
	t.Parallel()
	if validConflictMarkers([]byte("<<<<<<< ours\n=======\n>>>>>>> theirs"), 9, true) {
		t.Fatal("wrong-width markers staged")
	}
	if validConflictMarkers([]byte("< ours\n=\n> theirs"), 7, true) {
		t.Fatal("short complete marker block staged")
	}
	if !validConflictMarkers([]byte("< ours\na\n=\nb\n> theirs"), 1, false) {
		t.Fatal("custom width rejected")
	}
}

func TestConflictDiscoveryRootReplacementStale(t *testing.T) {
	t.Parallel()
	s, b := conflictFixture(t)
	old := b.Root + "-original"
	if err := os.Rename(b.Root, old); err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(old)
	if err := os.Mkdir(b.Root, 0700); err != nil {
		t.Fatal(err)
	}
	result, _, _ := conflictCall(t, s, b, "git.conflictRead", nil)
	if result.Code != "conflict_stale" {
		t.Fatal(result)
	}
}
