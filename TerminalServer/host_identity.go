package main

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

type hostIdentity struct {
	ServerID string `json:"serverID"`
	Epoch    string `json:"epoch"`
}

// Installation identity survives restarts. Never replace malformed identity:
// doing so would silently reassign persisted resources to another server.
func loadHostIdentity(dir string) (string, error) {
	path := filepath.Join(dir, "installation-id")
	file, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err == nil {
		defer file.Close()
		var bytes [16]byte
		if _, err := rand.Read(bytes[:]); err != nil {
			return "", err
		}
		id := hex.EncodeToString(bytes[:])
		if _, err := file.WriteString(id + "\n"); err != nil {
			return "", err
		}
		return id, file.Sync()
	}
	if !errors.Is(err, os.ErrExist) {
		return "", err
	}
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() {
		return "", fmt.Errorf("server installation identity is not a regular file")
	}
	file, err = os.Open(path)
	if err != nil {
		return "", err
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, 129))
	if err != nil {
		return "", err
	}
	id := strings.TrimSpace(string(data))
	decoded, err := hex.DecodeString(id)
	if len(data) > 128 || err != nil || len(decoded) != 16 || id != strings.ToLower(id) {
		return "", fmt.Errorf("invalid server installation identity; refusing to replace it")
	}
	return id, nil
}
