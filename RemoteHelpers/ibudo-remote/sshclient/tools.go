package sshclient

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"

	"ibudo-remote/internal/toolintegration"
)

func ToolIntegrationPayload(root string) ([]byte, error) {
	unavailable := errors.New("tool integrations unavailable")
	request := toolintegration.Request{}
	count, total := 0, 0
	for _, name := range []string{"ibudo.nvim", "ibudo-tmux"} {
		plugin := toolintegration.Plugin{Name: name}
		base := filepath.Join(root, name)
		err := filepath.WalkDir(base, func(path string, entry fs.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if entry.IsDir() {
				return nil
			}
			info, err := entry.Info()
			if err != nil || !info.Mode().IsRegular() {
				return unavailable
			}
			count++
			if count > 512 || info.Size() > int64(2*1024*1024-total) {
				return unavailable
			}
			file, err := os.Open(path)
			if err != nil {
				return err
			}
			contents, err := io.ReadAll(io.LimitReader(file, int64(2*1024*1024-total)+1))
			file.Close()
			if err != nil {
				return err
			}
			total += len(contents)
			if total > 2*1024*1024 {
				return unavailable
			}
			relative, err := filepath.Rel(base, path)
			if err != nil {
				return err
			}
			plugin.Files = append(plugin.Files, toolintegration.File{Path: filepath.ToSlash(relative), Contents: contents, Executable: info.Mode().Perm()&0111 != 0})
			return nil
		})
		if err != nil || len(plugin.Files) == 0 {
			return nil, unavailable
		}
		request.Plugins = append(request.Plugins, plugin)
	}
	payload, err := json.Marshal(request)
	if err != nil || len(payload) > 4*1024*1024 {
		return nil, unavailable
	}
	return payload, nil
}

func (i *Installation) InstallTools(ctx context.Context, root string, run RunCommand) error {
	payload, err := ToolIntegrationPayload(root)
	if err != nil {
		return err
	}
	script, _ := scripts.ReadFile("scripts/transport.sh")
	command := strings.Replace(string(script), `exec "$helper" serve --stdio --transport "$3"`, `[ -f "$helper" ] && [ ! -L "$helper" ] && [ -x "$helper" ] || exit 1
exec "$helper" internal-install-tool-integrations`, 1)
	command = strings.Join([]string{"sh", "-c", Quote(command), "sh", Quote(i.Catalog.AppVersion), Quote(i.Artifact.Platform)}, " ")
	output, err := run(ctx, command, payload)
	if err != nil {
		return err
	}
	if string(output) != "installed\n" && string(output) != "unchanged\n" {
		return errors.New("tool integrations unavailable")
	}
	return nil
}
