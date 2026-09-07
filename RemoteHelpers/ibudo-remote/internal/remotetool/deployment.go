package remotetool

import (
	"crypto/sha256"
	"embed"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"syscall"
)

//go:embed assets/*
var assets embed.FS

func Install(home string) (string, error) {
	if !validPath(home) {
		return "", errors.New("integration_unavailable")
	}
	files := []string{"ibudo.lua", "ibudo-nvim"}
	contents := map[string][]byte{}
	hash := sha256.New()
	for _, name := range files {
		data, err := assets.ReadFile("assets/" + name)
		if err != nil {
			return "", err
		}
		contents[name] = data
		hash.Write([]byte(name + "\x00"))
		hash.Write(data)
	}
	version := "remote-tool-" + hex.EncodeToString(hash.Sum(nil))
	base := filepath.Join(home, ".ibudo", "integrations")
	for _, dir := range []string{filepath.Join(home, ".ibudo"), base} {
		if err := os.Mkdir(dir, 0700); err != nil && !os.IsExist(err) {
			return "", err
		}
		info, err := os.Lstat(dir)
		if err != nil || !info.IsDir() || info.Mode().Perm()&0022 != 0 {
			return "", errors.New("integration_unavailable")
		}
		st, ok := info.Sys().(*syscall.Stat_t)
		if !ok || st.Uid != uint32(os.Geteuid()) {
			return "", errors.New("integration_unavailable")
		}
	}
	final := filepath.Join(base, version)
	if secureAsset(final, true) {
		for _, name := range files {
			if !secureAsset(filepath.Join(final, name), false, name == "ibudo-nvim") {
				return "", errors.New("integration_unavailable")
			}
			existing, err := os.ReadFile(filepath.Join(final, name))
			if err != nil || sha256.Sum256(existing) != sha256.Sum256(contents[name]) {
				return "", errors.New("integration_unavailable")
			}
		}
		return final, nil
	}
	temp, err := os.MkdirTemp(base, ".remote-tool-")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(temp)
	for _, name := range files {
		mode := os.FileMode(0600)
		if name == "ibudo-nvim" {
			mode = 0700
		}
		if err := os.WriteFile(filepath.Join(temp, name), contents[name], mode); err != nil {
			return "", err
		}
	}
	if err := os.Rename(temp, final); err != nil {
		return "", errors.New("integration_unavailable")
	}
	return final, nil
}

func secureAsset(path string, directory bool, executable ...bool) bool {
	mode := os.FileMode(0600)
	if directory || len(executable) > 0 && executable[0] {
		mode = 0700
	}
	info, err := os.Lstat(path)
	if err != nil || info.Mode().Perm() != mode {
		return false
	}
	if directory && !info.IsDir() || !directory && !info.Mode().IsRegular() {
		return false
	}
	stat, ok := info.Sys().(*syscall.Stat_t)
	return ok && stat.Uid == uint32(os.Geteuid())
}
