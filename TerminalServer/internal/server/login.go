package server

import (
	"errors"
	"log"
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
	runServerEnsure(socket, state, namespace, false, true)
}
