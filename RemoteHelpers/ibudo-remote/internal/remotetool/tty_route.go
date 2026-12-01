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
	Dual       bool   `json:"-"`
	Comments   bool   `json:"comments,omitempty"`
	Open       bool   `json:"open,omitempty"`
}

const DebugEnvironmentKey = "IBUDO_REMOTE_TOOL_DEBUG"

func toolRoot(home string) string {
	return OwnerToolRoot(home, os.Getenv(DebugEnvironmentKey) == "1")
}

func OwnerToolRoot(home string, debug bool) string {
	root := filepath.Join(home, ".ibudo")
	if debug {
		return filepath.Join(root, "dev")
	}
	return root
}

func PrepareOwnerToolRoot(home string, debug bool) error {
	if err := privateDirectory(OwnerToolRoot(home, false)); err != nil {
		return err
	}
	if debug {
		return privateDirectory(OwnerToolRoot(home, true))
	}
	return nil
}

func toolNamespace(home string) string { return filepath.Join(toolRoot(home), "remote-cwd-v1") }

func ttyRouteDirectory(root string, dual bool) string {
	if dual {
		return filepath.Join(root, "tool-routes-dual")
	}
	return filepath.Join(root, "tool-routes")
}

func routeDirectory(home string) string {
	return ttyRouteDirectory(toolRoot(home), false)
}

func routePath(home, tty string) string {
	return routePathInDirectory(routeDirectory(home), tty)
}

func routePathInDirectory(directory, tty string) string {
	digest := sha256.Sum256([]byte(tty))
	return filepath.Join(directory, hex.EncodeToString(digest[:]))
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
	helper, err := os.Executable()
	if err != nil {
		return err
	}
	_, err = PublishOwnerTTYRoute(filepath.Join(home, ".ibudo"), helper, channel, tty, shellPID, false, false, false)
	return err
}

func PublishOwnerTTYRoute(root, helper, channel, tty string, shellPID int, dual, comments, open bool) (func(), error) {
	if !validPath(root) || !validPath(tty) {
		return nil, errors.New("tool_unavailable")
	}
	info, err := os.Stat(tty)
	if err != nil || info.Mode()&os.ModeCharDevice == 0 {
		return nil, errors.New("tool_unavailable")
	}
	if _, err := remotecwd.ParseChannel(channel); err != nil {
		return nil, err
	}
	start, err := processStart(shellPID)
	if err != nil {
		return nil, err
	}
	directory := ttyRouteDirectory(root, dual)
	for _, path := range []string{root, directory} {
		if err := privateDirectory(path); err != nil {
			return nil, err
		}
	}
	helper, err = filepath.EvalSymlinks(helper)
	if err != nil || !SecureOwnerToolHelper(helper) {
		return nil, errors.New("tool_unavailable")
	}
	temporary, err := os.MkdirTemp(root, ".tool-helper-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(temporary)
	pointer := filepath.Join(temporary, "helper")
	if err := os.Symlink(helper, pointer); err != nil {
		return nil, err
	}
	if err := os.Rename(pointer, filepath.Join(root, "tool-helper")); err != nil {
		return nil, err
	}
	data, _ := json.Marshal(ttyRoute{Channel: channel, ShellPID: shellPID, ShellStart: start, Comments: comments, Open: open})
	file, err := os.CreateTemp(directory, ".route-")
	if err != nil {
		return nil, err
	}
	defer os.Remove(file.Name())
	if _, err := file.Write(data); err != nil {
		file.Close()
		return nil, err
	}
	identity, statErr := file.Stat()
	if err := file.Close(); err != nil {
		return nil, err
	}
	if statErr != nil {
		return nil, statErr
	}
	path := routePathInDirectory(directory, tty)
	if err := os.Rename(file.Name(), path); err != nil {
		return nil, err
	}
	return func() {
		if current, err := os.Lstat(path); err == nil && os.SameFile(current, identity) {
			_ = os.Remove(path)
		}
	}, nil
}

func SecureOwnerToolHelper(path string) bool {
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0022 != 0 || info.Mode().Perm()&0100 == 0 {
		return false
	}
	stat, ok := info.Sys().(*syscall.Stat_t)
	return ok && stat.Uid == uint32(os.Geteuid())
}

func channelForTTY(home, tty string, clientPID int) (string, error) {
	route, err := provenTTYRoute(home, tty, clientPID)
	return route.Channel, err
}

func provenTTYRoute(home, tty string, clientPID int) (ttyRoute, error) {
	if route, err := readTTYRoute(home, tty, clientPID, true); err == nil {
		return route, nil
	}
	return readTTYRoute(home, tty, clientPID, false)
}

func readTTYRoute(home, tty string, clientPID int, dual bool) (ttyRoute, error) {
	return readTTYRouteInRoot(toolRoot(home), tty, clientPID, dual)
}

func readTTYRouteInRoot(root, tty string, clientPID int, dual bool) (ttyRoute, error) {
	route, err := readTTYRouteIdentity(root, tty, clientPID, dual)
	if err != nil {
		return ttyRoute{}, err
	}
	if _, err := resolveTTYIngress(root, route.Channel); err != nil {
		return ttyRoute{}, err
	}
	return route, nil
}

func readTTYRouteIdentity(root, tty string, clientPID int, dual bool) (ttyRoute, error) {
	dir := ttyRouteDirectory(root, dual)
	path := routePathInDirectory(dir, tty)
	if !secureAsset(root, true) || !secureAsset(dir, true) || !secureAsset(path, false) {
		return ttyRoute{}, errors.New("tool_unavailable")
	}
	file, err := os.Open(path)
	if err != nil {
		return ttyRoute{}, err
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, 513))
	if err != nil || len(data) > 512 {
		return ttyRoute{}, errors.New("tool_unavailable")
	}
	var route ttyRoute
	if json.Unmarshal(data, &route) != nil {
		return ttyRoute{}, errors.New("tool_unavailable")
	}
	start, err := processStart(route.ShellPID)
	if err != nil || start != route.ShellStart || !processDescendsFrom(clientPID, route.ShellPID) {
		return ttyRoute{}, errors.New("tool_unavailable")
	}
	route.Dual = dual
	return route, nil
}

func resolveTTYIngress(root, channel string) (string, error) {
	parsed, err := remotecwd.ParseChannel(channel)
	if err != nil {
		return "", err
	}
	return remotecwd.Resolve(filepath.Join(root, "remote-cwd-v1"), parsed.LocatorHex())
}
func tmuxPaneChannel(home, socket, pane string) (string, error) {
	route, err := tmuxPaneRoute(home, socket, pane, true)
	return route.Channel, err
}

func tmuxPaneRoute(home, socket, pane string, dualSupported bool) (ttyRoute, error) {
	if !validPath(socket) || !validID(pane, '%') || !ownedSocket(socket) {
		return ttyRoute{}, errors.New("tool_unavailable")
	}
	rows, err := tmuxOutput("-S", socket, "list-clients", "-F", "#{client_tty}\t#{client_pid}\t#{pane_id}\t#{client_control_mode}")
	if err != nil {
		return ttyRoute{}, err
	}
	var owner []string
	for _, row := range strings.Split(rows, "\n") {
		fields := strings.Split(row, "\t")
		if len(fields) != 4 || fields[2] != pane || fields[3] != "0" {
			continue
		}
		if owner != nil {
			return ttyRoute{}, errors.New("ambiguous_tool_owner")
		}
		owner = fields
	}
	if owner == nil {
		return ttyRoute{}, errors.New("tool_unavailable")
	}
	pid, err := strconv.Atoi(owner[1])
	if err != nil {
		return ttyRoute{}, err
	}
	if dualSupported {
		return provenTTYRoute(home, owner[0], pid)
	}
	return readTTYRoute(home, owner[0], pid, false)
}

var ErrNoRemoteRoute = errors.New("no_remote_route")

func ProbeToolRoute(home string, dualSupported bool) (string, error) {
	socket := strings.Split(os.Getenv("TMUX"), ",")[0]
	pane := os.Getenv("TMUX_PANE")
	if !validPath(socket) || !validID(pane, '%') || !ownedSocket(socket) {
		return "", errors.New("tool_unavailable")
	}
	panes, err := tmuxOutput("-S", socket, "list-panes", "-a", "-F", "#{session_id}\t#{pane_id}")
	if err != nil {
		return "", err
	}
	sessions := map[string]bool{}
	for _, row := range strings.Split(panes, "\n") {
		fields := strings.Split(row, "\t")
		if len(fields) == 2 && fields[1] == pane {
			sessions[fields[0]] = true
		}
	}
	if len(sessions) == 0 {
		return "", errors.New("tool_unavailable")
	}
	rows, err := tmuxOutput("-S", socket, "list-clients", "-F", "#{client_tty}\t#{session_id}\t#{client_control_mode}")
	if err != nil {
		return "", err
	}
	owners := 0
	for _, row := range strings.Split(rows, "\n") {
		fields := strings.Split(row, "\t")
		if len(fields) != 3 || fields[2] != "0" || !sessions[fields[1]] {
			continue
		}
		owners++
		_, legacyErr := os.Lstat(routePath(home, fields[0]))
		_, dualErr := os.Lstat(routePathInDirectory(ttyRouteDirectory(toolRoot(home), true), fields[0]))
		if legacyErr != nil && (!dualSupported || dualErr != nil) {
			continue
		}
		route, err := tmuxPaneRoute(home, socket, pane, dualSupported)
		if err != nil {
			return "", err
		}
		if route.Dual {
			if route.Open {
				return "dual-comments-open", nil
			}
			if route.Comments {
				return "dual-comments", nil
			}
			return "dual", nil
		}
		return "remote", nil
	}
	if owners == 0 && (os.Getenv("IBUDO_REMOTE_TOOL_CHANNEL") != "" || os.Getenv("IBUDO_REMOTE_TOOL_CHANNEL_FILE") != "") {
		return "", errors.New("tool_unavailable")
	}
	return "", ErrNoRemoteRoute
}
