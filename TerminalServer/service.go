package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"syscall"
	"time"
)

const protocolVersion = 1

// An answering but incompatible endpoint is never replaced: it may own live terminals.
func probeServer(path string) (int, error) {
	conn, err := net.DialTimeout("unix", path, time.Second)
	if err != nil {
		return 0, err
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(time.Second))
	if err := json.NewEncoder(conn).Encode(request{Op: "hello"}); err != nil {
		return 0, err
	}
	var response event
	if err := json.NewDecoder(conn).Decode(&response); err != nil {
		return 0, err
	}
	if response.Type != "hello" || response.ProtocolVersion != protocolVersion || response.ServerPID <= 0 {
		return 0, fmt.Errorf("incompatible local server; close its terminals before updating it")
	}
	return response.ServerPID, nil
}

func ensureServer(socketPath, stateDir, appearancePath string) error {
	if !filepath.IsAbs(socketPath) || !filepath.IsAbs(stateDir) {
		return fmt.Errorf("absolute --socket and --state-dir required")
	}
	if err := os.MkdirAll(stateDir, 0700); err != nil {
		return err
	}
	lock, err := os.OpenFile(filepath.Join(stateDir, "startup.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return err
	}
	defer lock.Close()
	deadline := time.Now().Add(8 * time.Second)
	for {
		err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			break
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) || time.Now().After(deadline) {
			return fmt.Errorf("local server startup lock: %w", err)
		}
		time.Sleep(50 * time.Millisecond)
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)
	if _, err = probeServer(socketPath); err == nil {
		return nil
	}
	if !errors.Is(err, syscall.ENOENT) && !errors.Is(err, syscall.ECONNREFUSED) {
		return err
	}
	// Only a refused socket is stale. Timeouts and malformed responses are not evidence of absence.
	if errors.Is(err, syscall.ECONNREFUSED) {
		info, statErr := os.Lstat(socketPath)
		if statErr != nil {
			return statErr
		}
		if info.Mode()&os.ModeSocket == 0 {
			return fmt.Errorf("refusing to replace non-socket path: %s", socketPath)
		}
		if err = os.Remove(socketPath); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	executable, err := os.Executable()
	if err != nil {
		return err
	}
	output, err := os.OpenFile(filepath.Join(stateDir, "server.log"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	defer output.Close()
	command := exec.Command(executable, "--socket", socketPath, "--state-dir", stateDir)
	if appearancePath != "" {
		command.Args = append(command.Args, "--appearance", appearancePath)
	}
	command.Stdout, command.Stderr = output, output
	command.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if err = command.Start(); err != nil {
		return err
	}
	exited := make(chan error, 1)
	go func() { exited <- command.Wait() }()
	for time.Now().Before(deadline) {
		if pid, err := probeServer(socketPath); err == nil {
			return os.WriteFile(filepath.Join(stateDir, "server.pid"), []byte(strconv.Itoa(pid)), 0600)
		}
		select {
		case err := <-exited:
			return fmt.Errorf("local server exited during startup (%v); see server.log", err)
		case <-time.After(50 * time.Millisecond):
		}
	}
	// Do not kill a potentially healthy server merely because readiness timed out.
	return fmt.Errorf("local server startup timed out; see server.log")
}
