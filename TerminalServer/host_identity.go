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
// An empty file (creation interrupted before its write was durable) holds no
// identity to protect, and refusing it would stop the server starting forever.
func loadHostIdentity(dir string) (string, error) {
	id, empty, err := ensureHostIdentity(dir)
	if empty {
		if err := os.Remove(filepath.Join(dir, "installation-id")); err != nil {
			return "", err
		}
		id, _, err = ensureHostIdentity(dir)
	}
	return id, err
}

func ensureHostIdentity(dir string) (string, bool, error) {
	path := filepath.Join(dir, "installation-id")
	file, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err == nil {
		defer file.Close()
		var bytes [16]byte
		if _, err := rand.Read(bytes[:]); err != nil {
			return "", false, err
		}
		id := hex.EncodeToString(bytes[:])
		if _, err := file.WriteString(id + "\n"); err != nil {
			return "", false, err
		}
		return id, false, file.Sync()
	}
	if !errors.Is(err, os.ErrExist) {
		return "", false, err
	}
	return readHostIdentity(path)
}

func readHostIdentity(path string) (string, bool, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return "", false, err
	}
	if !info.Mode().IsRegular() {
		return "", false, fmt.Errorf("server installation identity is not a regular file")
	}
	file, err := os.Open(path)
	if err != nil {
		return "", false, err
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, 129))
	if err != nil {
		return "", false, err
	}
	id := strings.TrimSpace(string(data))
	if len(data) == 0 {
		return "", true, nil
	}
	decoded, err := hex.DecodeString(id)
	if len(data) > 128 || err != nil || len(decoded) != 16 || id != strings.ToLower(id) {
		return "", false, fmt.Errorf("invalid server installation identity; refusing to replace it")
	}
	return id, false, nil
}
