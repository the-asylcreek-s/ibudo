package main

import (
	"errors"
	"log"
	"os"
	"os/user"
	"path/filepath"
	"strings"
)

func loginServerPaths(home, namespace string) (socket, state string, err error) {
	if !filepath.IsAbs(home) {
		return "", "", errors.New("absolute login home directory required")
	}
	if strings.TrimSpace(namespace) == "" || namespace == "." || namespace == ".." || filepath.Base(namespace) != namespace {
		return "", "", errors.New("a storage namespace directory name is required")
	}
	state = filepath.Join(home, "Library", "Application Support", namespace, "server")
	return filepath.Join(state, "server.sock"), state, nil
}

func ensureServerAtLogin(namespace string) {
	account, err := user.Current()
	if err != nil {
		log.Fatal(err)
	}
	socket, state, err := loginServerPaths(account.HomeDir, namespace)
	if err != nil {
		log.Fatal(err)
	}
	// Only the owner GUI prepares the database and publishes its storage binding.
	if _, err := os.Stat(filepath.Join(state, "storage-binding.json")); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			log.Print("local server login startup skipped: open Ibudo to set up storage")
			return
		}
		log.Fatal(err)
	}
	runServerEnsure(socket, state, false)
}
