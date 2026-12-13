package remotegit

import (
	"context"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
)

func (service *Service) file(ctx context.Context, root string, request Request) Result {
	if request.Method == "git.markerStat" {
		name := request.Marker
		switch name {
		case "MERGE_HEAD", "rebase-merge", "rebase-apply", "sequencer", "CHERRY_PICK_HEAD", "REVERT_HEAD":
		default:
			return Result{ExitCode: 126, Code: "invalid_path"}
		}
		var output []byte
		result := service.run(ctx, root, Request{Arguments: []string{"rev-parse", "--path-format=absolute", "--git-path", name}, TimeoutMS: 5000, StdoutLimit: 16384}, nil, func(event Event) error {
			if event.Kind == "stdout" {
				output = append(output, event.Data...)
			}
			return nil
		})
		if result.ExitCode != 0 || result.StdoutTruncated {
			return Result{ExitCode: 1, Code: "invalid_path"}
		}
		info, err := os.Stat(strings.TrimSuffix(string(output), "\n"))
		return fileInfo(info, err)
	}
	if request.Path == "" || filepath.IsAbs(request.Path) || filepath.Clean(request.Path) != request.Path || request.Path == ".." || strings.HasPrefix(request.Path, "../") || strings.ContainsRune(request.Path, 0) {
		return Result{ExitCode: 126, Code: "invalid_path"}
	}
	owned, err := os.OpenRoot(root)
	if err != nil {
		return Result{ExitCode: 1, Code: "invalid_path"}
	}
	defer owned.Close()
	info, err := owned.Lstat(request.Path)
	result := fileInfo(info, err)
	if result.Code != "" || request.Method == "git.stat" {
		return result
	}
	if result.Kind == "missing" {
		result.ExitCode = 1
		result.Code = "missing"
		return result
	}
	if request.Offset < 0 || request.MaxBytes < 1 || request.MaxBytes > ChunkBytes {
		return Result{ExitCode: 126, Code: "invalid_request"}
	}
	if info.Mode()&os.ModeSymlink != 0 {
		target, err := owned.Readlink(request.Path)
		if err != nil {
			return Result{ExitCode: 1, Code: "invalid_path"}
		}
		data := []byte(target)
		result.Size = int64(len(data))
		if request.Offset < int64(len(data)) {
			result.Data = data[request.Offset:min(int64(len(data)), request.Offset+int64(request.MaxBytes))]
		}
		return result
	}
	if !info.Mode().IsRegular() {
		return Result{ExitCode: 1, Code: "invalid_path"}
	}
	file, err := owned.OpenFile(request.Path, os.O_RDONLY|syscall.O_NONBLOCK|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return Result{ExitCode: 1, Code: "invalid_path"}
	}
	defer file.Close()
	opened, err := file.Stat()
	if err != nil || !os.SameFile(info, opened) {
		return Result{ExitCode: 1, Code: "changed"}
	}
	data := make([]byte, request.MaxBytes)
	n, err := file.ReadAt(data, request.Offset)
	if err != nil && err != io.EOF {
		return Result{ExitCode: 1, Code: "read_failed"}
	}
	result.Data = data[:n]
	return result
}

func fileInfo(info os.FileInfo, err error) Result {
	if os.IsNotExist(err) {
		return Result{Kind: "missing"}
	}
	if err != nil {
		return Result{ExitCode: 1, Code: "invalid_path"}
	}
	kind := "other"
	if info.Mode().IsRegular() {
		kind = "file"
	} else if info.IsDir() {
		kind = "directory"
	} else if info.Mode()&os.ModeSymlink != 0 {
		kind = "symlink"
	}
	return Result{Kind: kind, Size: info.Size(), ModTimeNS: info.ModTime().UnixNano()}
}
