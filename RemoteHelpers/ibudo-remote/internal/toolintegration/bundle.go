package toolintegration

import (
	"bytes"
	"encoding/json"
	"io"
	"io/fs"
	"os"
	"path/filepath"
)

func InstallBundle(root, home string, debug bool) error {
	var request Request
	count, size := 0, 0
	for _, name := range names {
		plugin := Plugin{Name: name}
		tree := os.DirFS(filepath.Join(root, name))
		err := fs.WalkDir(tree, ".", func(path string, entry fs.DirEntry, err error) error {
			if err != nil || entry.IsDir() {
				return err
			}
			if !entry.Type().IsRegular() || count >= maxFiles {
				return unavailable
			}
			info, err := entry.Info()
			if err != nil || info.Size() > int64(maxContents-size) {
				return unavailable
			}
			file, err := tree.Open(path)
			if err != nil {
				return err
			}
			defer file.Close()
			data, err := io.ReadAll(io.LimitReader(file, int64(maxContents-size+1)))
			if err != nil || len(data) > maxContents-size {
				return unavailable
			}
			plugin.Files = append(plugin.Files, File{Path: path, Contents: data, Executable: info.Mode().Perm()&0111 != 0})
			count++
			size += len(data)
			return nil
		})
		if err != nil {
			return err
		}
		request.Plugins = append(request.Plugins, plugin)
	}
	data, err := json.Marshal(request)
	if err != nil {
		return err
	}
	_, err = install(bytes.NewReader(data), home, debug)
	return err
}
