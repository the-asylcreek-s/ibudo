package remotetool

import (
	"errors"
	"ibudo-remote/internal/ingress"
	"ibudo-remote/internal/remotecwd"
	"io"
	"os"
	"path/filepath"
	"strings"
)

func ChannelFromEnvironment(home string) (string, error) {
	if tmux := os.Getenv("TMUX"); tmux != "" {
		return tmuxPaneChannel(home, strings.Split(tmux, ",")[0], os.Getenv("TMUX_PANE"))
	}
	value := os.Getenv("IBUDO_REMOTE_TOOL_CHANNEL")
	if value != "" {
		if _, err := remotecwd.ParseChannel(value); err != nil {
			return "", err
		}
		return value, nil
	}
	file := os.Getenv("IBUDO_REMOTE_TOOL_CHANNEL_FILE")
	if !validPath(file) || filepath.Base(file) != ingress.ToolChannelName || !secureAsset(filepath.Dir(file), true) || !secureAsset(file, false) {
		return "", errors.New("tool_unavailable")
	}
	data, err := readChannelFile(file)
	if err != nil || len(data) > remotecwd.MaximumChannelBytes {
		return "", errors.New("tool_unavailable")
	}
	channel, err := remotecwd.ParseChannel(string(data))
	if err != nil {
		return "", errors.New("tool_unavailable")
	}
	socket, err := remotecwd.Resolve(remotecwd.DefaultNamespace(home), channel.LocatorHex())
	if err != nil || filepath.Dir(socket) != filepath.Dir(file) {
		return "", errors.New("tool_unavailable")
	}
	return string(data), nil
}
func PublishChannelFile(home, value string) (string, error) {
	if !validPath(home) {
		return "", errors.New("tool_unavailable")
	}
	channel, err := remotecwd.ParseChannel(value)
	if err != nil {
		return "", errors.New("tool_unavailable")
	}
	socket, err := remotecwd.Resolve(remotecwd.DefaultNamespace(home), channel.LocatorHex())
	if err != nil {
		return "", errors.New("tool_unavailable")
	}
	base := filepath.Dir(socket)
	if !secureAsset(base, true) {
		return "", errors.New("tool_unavailable")
	}
	file := filepath.Join(base, ingress.ToolChannelName)
	if secureAsset(file, false) {
		data, err := readChannelFile(file)
		if err == nil && string(data) == value {
			return file, nil
		}
		return "", errors.New("tool_unavailable")
	}
	output, err := os.OpenFile(file, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return "", errors.New("tool_unavailable")
	}
	if _, err = output.WriteString(value); err != nil {
		output.Close()
		os.Remove(file)
		return "", errors.New("tool_unavailable")
	}
	if err = output.Close(); err != nil {
		os.Remove(file)
		return "", errors.New("tool_unavailable")
	}
	return file, nil
}

func readChannelFile(path string) ([]byte, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, remotecwd.MaximumChannelBytes+1))
	if err != nil || len(data) > remotecwd.MaximumChannelBytes {
		return nil, errors.New("tool_unavailable")
	}
	return data, nil
}
