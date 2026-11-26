package hosttools

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"

	"ibudo-remote/internal/remotetool"
	"ibudo-remote/internal/toolintegration"
)

// Install returns a stable, user-owned copy of the helper bundled with this server.
func Install(resources, helper, home string, debug bool) (string, error) {
	info, err := os.Lstat(helper)
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm() != 0755 || info.Size() < 1 || info.Size() > 64<<20 {
		return "", errors.New("invalid bundled host tool helper")
	}
	content, err := os.ReadFile(helper)
	if err != nil || int64(len(content)) != info.Size() {
		return "", errors.New("host tool helper unavailable")
	}
	digest := sha256.Sum256(content)
	if err := toolintegration.InstallBundle(filepath.Join(resources, "tool-integrations"), home, debug); err != nil {
		return "", err
	}
	base := remotetool.OwnerToolRoot(home, debug)
	if err := remotetool.PrepareOwnerToolRoot(home, debug); err != nil {
		return "", err
	}
	target := filepath.Join(base, "host-tool-"+hex.EncodeToString(digest[:]))
	if info, err := os.Lstat(target); err == nil && info.Size() == int64(len(content)) && remotetool.SecureOwnerToolHelper(target) {
		if current, err := os.ReadFile(target); err == nil && bytes.Equal(current, content) {
			return target, nil
		}
	}
	stage, err := os.CreateTemp(base, ".host-tool-")
	if err != nil {
		return "", err
	}
	defer os.Remove(stage.Name())
	defer stage.Close()
	if _, err := stage.Write(content); err != nil {
		return "", err
	}
	if err := stage.Chmod(0700); err != nil {
		return "", err
	}
	if err := stage.Close(); err != nil {
		return "", err
	}
	if err := os.Rename(stage.Name(), target); err != nil {
		return "", err
	}
	return target, nil
}
