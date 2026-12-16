package remotetool

import (
	"bytes"
	"context"
	"errors"
	"io"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
	"unicode/utf8"

	"ibudo-remote/tmuxwatch"
	"ibudo-remote/toolpath"
)

type boundedOutput struct{ bytes.Buffer }

func (b *boundedOutput) Write(p []byte) (int, error) {
	if b.Len()+len(p) > MaximumBytes {
		return 0, errors.New("output_limit")
	}
	return b.Buffer.Write(p)
}

// tmuxToolsForTesting replaces the process-wide tmux lookup. It is nil outside tests.
var tmuxToolsForTesting atomic.Pointer[toolpath.Resolver]

// SetTmuxToolsForTesting makes tmux lookups use resolver until the returned restore runs.
func SetTmuxToolsForTesting(resolver *toolpath.Resolver) (restore func()) {
	previous := tmuxToolsForTesting.Swap(resolver)
	return func() { tmuxToolsForTesting.Store(previous) }
}

func tmuxResolver() *toolpath.Resolver {
	if resolver := tmuxToolsForTesting.Load(); resolver != nil {
		return resolver
	}
	return toolpath.Default
}

func tmuxOutput(args ...string) (string, error) {
	return tmuxOutputForServer(0, args...)
}

// tmuxOutputForServer runs tmux with the binary of the server serverPID, so the client matches
// the server's protocol version. A PID of 0 resolves tmux on the login-shell PATH.
func tmuxOutputForServer(serverPID int, args ...string) (string, error) {
	executable, err := tmuxResolver().Tmux(context.Background(), serverPID)
	if err != nil {
		return "", errors.New("tool_unavailable")
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	command := toolpath.TmuxCommand(ctx, executable, args...)
	var output boundedOutput
	command.Stdout = &output
	command.Stderr = io.Discard
	if command.Run() != nil {
		return "", errors.New("tmux_unavailable")
	}
	return strings.TrimSuffix(output.String(), "\n"), nil
}

func tmuxClientPID(socket, client string) (int, error) {
	rows, err := tmuxOutput("-S", socket, "list-clients", "-F", "#{client_tty}\t#{client_pid}\t#{client_control_mode}")
	if err != nil {
		return 0, err
	}
	pid := 0
	for _, row := range strings.Split(rows, "\n") {
		fields := strings.Split(row, "\t")
		if len(fields) != 3 || fields[0] != client || fields[2] != "0" {
			continue
		}
		if pid != 0 {
			return 0, errors.New("tmux_unavailable")
		}
		pid, err = strconv.Atoi(fields[1])
		if err != nil {
			return 0, err
		}
	}
	if pid <= 1 {
		return 0, errors.New("tmux_unavailable")
	}
	return pid, nil
}
func tmuxPaneTargets(panes []tmuxwatch.PaneRow, current *Tmux) []Target {
	groups := [3][]Target{}
	seen := map[string]bool{}
	for _, pane := range panes {
		add := func(group int, target Target) {
			if !seen[target.ID] && text(target.Name) && text(target.Subtitle) {
				seen[target.ID] = true
				groups[group] = append(groups[group], target)
			}
		}
		windowIndex, paneIndex := strconv.Itoa(pane.WindowIndex), strconv.Itoa(pane.PaneIndex)
		sessionSubtitle := "Session"
		if pane.SessionID == current.SessionID {
			sessionSubtitle = "Current session"
		}
		add(0, Target{Kind: "session", ID: pane.SessionID, Name: tmuxLabel(pane.SessionName, "Session"), Subtitle: sessionSubtitle})
		if pane.SessionID != current.SessionID {
			continue
		}
		windowSubtitle := "Window " + windowIndex
		if pane.WindowID == current.WindowID {
			windowSubtitle = "Current window"
		}
		add(1, Target{Kind: "window", ID: pane.WindowID, Name: tmuxLabel(pane.WindowName, "Window "+windowIndex), Subtitle: windowSubtitle})
		if pane.WindowID != current.WindowID {
			continue
		}
		paneSubtitle := "Pane " + paneIndex
		if pane.PaneID == current.PaneID {
			paneSubtitle = "Current pane"
		}
		if window := strings.TrimSpace(pane.WindowName); window != "" {
			paneSubtitle += " in " + shortTmuxLabel(window)
		}
		add(2, Target{Kind: "pane", ID: pane.PaneID, Name: tmuxLabel(pane.Title, "Pane "+paneIndex), Subtitle: paneSubtitle})
	}
	targets := []Target{}
	for _, group := range groups {
		for _, target := range group {
			if len(targets) == 64 {
				return targets
			}
			targets = append(targets, target)
		}
	}
	return targets
}

func tmuxLabel(value, fallback string) string {
	if value = strings.TrimSpace(value); value != "" {
		return shortTmuxLabel(value)
	}
	return fallback
}

func shortTmuxLabel(value string) string {
	if len(value) <= 64 {
		return value
	}
	value = value[:61]
	for !utf8.ValidString(value) {
		value = value[:len(value)-1]
	}
	return value + "…"
}
