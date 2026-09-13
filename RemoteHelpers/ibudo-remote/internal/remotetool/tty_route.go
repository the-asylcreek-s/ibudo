package remotetool

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"

	"ibudo-remote/internal/remotecwd"
)

type ttyRoute struct {
	Channel    string `json:"channel"`
	ShellPID   int    `json:"shellPID"`
	ShellStart string `json:"shellStart"`
}

func routeDirectory(home string) string { return filepath.Join(home, ".ibudo", "tool-routes") }
func routePath(home, tty string) string {
	digest := sha256.Sum256([]byte(tty))
	return filepath.Join(routeDirectory(home), hex.EncodeToString(digest[:]))
}
func privateDirectory(path string) error {
	if err := os.Mkdir(path, 0700); err != nil && !os.IsExist(err) {
		return err
	}
	if !secureAsset(path, true) {
		return errors.New("tool_unavailable")
	}
	return nil
}
func processStart(pid int) (string, error) {
	if pid <= 1 {
		return "", errors.New("tool_unavailable")
	}
	value, err := commandOutput("/usr/bin/env", "LC_ALL=C", "ps", "-p", strconv.Itoa(pid), "-o", "lstart=")
	if err != nil || strings.TrimSpace(value) == "" {
		return "", errors.New("tool_unavailable")
	}
	return strings.TrimSpace(value), nil
}
func processDescendsFrom(pid, parent int) bool {
	for i := 0; i < 32 && pid > 1; i++ {
		if pid == parent {
			return true
		}
		value, err := commandOutput("ps", "-p", strconv.Itoa(pid), "-o", "ppid=")
		if err != nil {
			return false
		}
		pid, err = strconv.Atoi(strings.TrimSpace(value))
		if err != nil {
			return false
		}
	}
	return false
}
func PublishTTYRoute(home, channel, tty string, shellPID int) error {
	if !validPath(home) || !validPath(tty) {
		return errors.New("tool_unavailable")
	}
	info, err := os.Stat(tty)
	if err != nil || info.Mode()&os.ModeCharDevice == 0 {
		return errors.New("tool_unavailable")
	}
	if _, err := remotecwd.ParseChannel(channel); err != nil {
		return err
	}
	start, err := processStart(shellPID)
	if err != nil {
		return err
	}
	for _, path := range []string{filepath.Join(home, ".ibudo"), routeDirectory(home)} {
		if err := privateDirectory(path); err != nil {
			return err
		}
	}
	helper, err := os.Executable()
	if err != nil {
		return err
	}
	helper, err = filepath.EvalSymlinks(helper)
	if err != nil {
		return err
	}
	helperInfo, err := os.Stat(helper)
	if err != nil || !helperInfo.Mode().IsRegular() || helperInfo.Mode().Perm()&0022 != 0 {
		return errors.New("tool_unavailable")
	}
	stat, ok := helperInfo.Sys().(*syscall.Stat_t)
	if !ok || stat.Uid != uint32(os.Geteuid()) {
		return errors.New("tool_unavailable")
	}
	temporary, err := os.MkdirTemp(filepath.Join(home, ".ibudo"), ".tool-helper-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(temporary)
	pointer := filepath.Join(temporary, "helper")
	if err := os.Symlink(helper, pointer); err != nil {
		return err
	}
	if err := os.Rename(pointer, filepath.Join(home, ".ibudo", "tool-helper")); err != nil {
		return err
	}
	data, _ := json.Marshal(ttyRoute{channel, shellPID, start})
	file, err := os.CreateTemp(routeDirectory(home), ".route-")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	if _, err := file.Write(data); err != nil {
		file.Close()
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	return os.Rename(file.Name(), routePath(home, tty))
}
func channelForTTY(home, tty string, clientPID int) (string, error) {
	path := routePath(home, tty)
	if !secureAsset(filepath.Join(home, ".ibudo"), true) || !secureAsset(routeDirectory(home), true) || !secureAsset(path, false) {
		return "", errors.New("tool_unavailable")
	}
	file, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, 513))
	if err != nil || len(data) > 512 {
		return "", errors.New("tool_unavailable")
	}
	var route ttyRoute
	if json.Unmarshal(data, &route) != nil {
		return "", errors.New("tool_unavailable")
	}
	start, err := processStart(route.ShellPID)
	if err != nil || start != route.ShellStart || !processDescendsFrom(clientPID, route.ShellPID) {
		return "", errors.New("tool_unavailable")
	}
	parsed, err := remotecwd.ParseChannel(route.Channel)
	if err != nil {
		return "", err
	}
	if _, err := remotecwd.Resolve(remotecwd.DefaultNamespace(home), parsed.LocatorHex()); err != nil {
		return "", err
	}
	return route.Channel, nil
}
func tmuxPaneChannel(home, socket, pane string) (string, error) {
	if !validPath(socket) || !validID(pane, '%') || !ownedSocket(socket) {
		return "", errors.New("tool_unavailable")
	}
	rows, err := tmuxOutput("-S", socket, "list-clients", "-F", "#{client_tty}\t#{client_pid}\t#{pane_id}\t#{client_control_mode}")
	if err != nil {
		return "", err
	}
	var owner []string
	for _, row := range strings.Split(rows, "\n") {
		fields := strings.Split(row, "\t")
		if len(fields) != 4 || fields[2] != pane || fields[3] != "0" {
			continue
		}
		if owner != nil {
			return "", errors.New("ambiguous_tool_owner")
		}
		owner = fields
	}
	if owner == nil {
		return "", errors.New("tool_unavailable")
	}
	pid, err := strconv.Atoi(owner[1])
	if err != nil {
		return "", err
	}
	return channelForTTY(home, owner[0], pid)
}

var ErrNoRemoteRoute = errors.New("no_remote_route")

func ProbeToolRoute(home string) error {
	socket := strings.Split(os.Getenv("TMUX"), ",")[0]
	pane := os.Getenv("TMUX_PANE")
	if !validPath(socket) || !validID(pane, '%') || !ownedSocket(socket) {
		return errors.New("tool_unavailable")
	}
	panes, err := tmuxOutput("-S", socket, "list-panes", "-a", "-F", "#{session_id}\t#{pane_id}")
	if err != nil {
		return err
	}
	sessions := map[string]bool{}
	for _, row := range strings.Split(panes, "\n") {
		fields := strings.Split(row, "\t")
		if len(fields) == 2 && fields[1] == pane {
			sessions[fields[0]] = true
		}
	}
	if len(sessions) == 0 {
		return errors.New("tool_unavailable")
	}
	rows, err := tmuxOutput("-S", socket, "list-clients", "-F", "#{client_tty}\t#{session_id}\t#{client_control_mode}")
	if err != nil {
		return err
	}
	owners := 0
	for _, row := range strings.Split(rows, "\n") {
		fields := strings.Split(row, "\t")
		if len(fields) != 3 || fields[2] != "0" || !sessions[fields[1]] {
			continue
		}
		owners++
		if _, err := os.Lstat(routePath(home, fields[0])); err == nil {
			_, err := tmuxPaneChannel(home, socket, pane)
			return err
		}
	}
	if owners == 0 && (os.Getenv("IBUDO_REMOTE_TOOL_CHANNEL") != "" || os.Getenv("IBUDO_REMOTE_TOOL_CHANNEL_FILE") != "") {
		return errors.New("tool_unavailable")
	}
	return ErrNoRemoteRoute
}
