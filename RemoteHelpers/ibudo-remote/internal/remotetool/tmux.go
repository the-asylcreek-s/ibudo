package remotetool

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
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
func MonitorTmux(home, socket, client string) error {
	if !validPath(socket) || !validPath(client) || !ownedSocket(socket) {
		return errors.New("tmux_unavailable")
	}
	pid, err := tmuxClientPID(socket, client)
	if err != nil {
		return err
	}
	start, err := processStart(pid)
	if err != nil {
		return err
	}
	route, err := provenTTYRoute(home, client, pid)
	if err != nil {
		return err
	}
	channel := route.Channel
	key := sha256.Sum256([]byte(socket + "\x00" + client))
	root := toolRoot(home)
	lock, err := os.OpenFile(filepath.Join(ttyRouteDirectory(root, route.Dual), fmt.Sprintf("monitor-%x", key)), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return err
	}
	defer lock.Close()
	identity := strconv.Itoa(pid) + "\x00" + start + "\x00" + channel
	for attempt := 0; ; attempt++ {
		if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err == nil {
			break
		}
		data, _ := os.ReadFile(lock.Name())
		if string(data) == identity || attempt >= 20 {
			return nil
		}
		time.Sleep(100 * time.Millisecond)
	}
	if err := lock.Truncate(0); err != nil {
		return err
	}
	if _, err := lock.WriteString(identity); err != nil {
		return err
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)
	instance := token()
	generation, sequence := uint64(1), uint64(0)
	var registration *Registration
	defer func() {
		if registration != nil {
			_, _ = Send(home, channel, Request{Method: "tool.unregister", Address: registration.Address, RegistrationID: registration.RegistrationID, RegistrationGeneration: registration.RegistrationGeneration, CapabilityID: registration.CapabilityID, Sequence: sequence + 1})
		}
	}()
	var previous []byte
	var ingress string
	lastReport := time.Time{}
	failures := 0
	for failures < 12 {
		currentPID, err := tmuxClientPID(socket, client)
		if err != nil || currentPID != pid {
			return nil
		}
		currentStart, err := processStart(pid)
		if err != nil || currentStart != start {
			return nil
		}
		state, _ := tmuxOutput("-S", socket, "show-options", "-gqv", "@ibudo-tmux-runtime-state")
		if state == "inactive" {
			return nil
		}
		currentRoute, err := readTTYRouteIdentity(root, client, pid, route.Dual)
		if err != nil || currentRoute.Channel != channel {
			return nil
		}
		// The SSH TTY can outlive the primary helper. A replacement publishes
		// a different socket and must receive a fresh registration.
		nextIngress, err := resolveTTYIngress(root, channel)
		if nextIngress != ingress && registration != nil {
			registration = nil
			generation++
			sequence = 0
		}
		ingress = nextIngress
		if err != nil {
			failures++
			time.Sleep(time.Second)
			continue
		}
		r, err := tmuxContextAt(socket, client)
		if err != nil {
			return nil
		}
		contextBytes, _ := json.Marshal(r)
		if registration != nil && bytes.Equal(previous, contextBytes) && time.Since(lastReport) < 5*time.Second {
			time.Sleep(time.Second)
			continue
		}
		r.Address = Address{ToolKind: "tmux", ToolInstanceID: instance, ToolGeneration: generation}
		r.Method = "tool.register"
		if registration != nil {
			sequence++
			r.Address = registration.Address
			r.Method = "tool.context.update"
			r.RegistrationID = registration.RegistrationID
			r.RegistrationGeneration = registration.RegistrationGeneration
			r.CapabilityID = registration.CapabilityID
			r.Sequence = sequence
			r.SocketPath = ""
			r.ClientID = ""
		}
		data, err := Send(home, channel, r)
		if err != nil {
			registration = nil
			generation++
			sequence = 0
			failures++
		} else {
			failures = 0
			previous = contextBytes
			lastReport = time.Now()
			if registration == nil {
				var value Registration
				if json.Unmarshal(data, &value) != nil || value.RegistrationID == "" {
					return errors.New("tmux_unavailable")
				}
				registration = &value
			}
		}
		time.Sleep(time.Second)
	}
	return nil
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
func tmuxContext(client string) (Request, error) {
	// The tmux client no longer inherits TMUX, so name the server's socket explicitly.
	return tmuxContextAt(strings.Split(os.Getenv("TMUX"), ",")[0], client)
}
func tmuxContextAt(socket, client string) (Request, error) {
	if !validPath(socket) {
		return Request{}, errors.New("tmux_unavailable")
	}
	active, err := tmuxOutput("-S", socket, "list-clients", "-F", tmuxClientFormat)
	if err != nil {
		return Request{}, err
	}
	fields, err := owningTmuxClientFields(active, client)
	if err != nil {
		return Request{}, err
	}
	tmux := &Tmux{ServerID: fields[0], SessionID: fields[1], WindowID: fields[2], PaneID: fields[3], Targets: []Target{}}
	rows, err := tmuxOutput("-S", socket, "list-panes", "-a", "-F", "#{session_id}\t#{window_id}\t#{pane_id}\t#{session_name}\t#{window_name}\t#{window_index}\t#{pane_index}\t#{pane_title}")
	if err != nil {
		return Request{}, err
	}
	tmux.Targets = tmuxTargets(rows, tmux)
	cwd := fields[4]
	r := Request{SocketPath: socket, ClientID: client, Tmux: tmux, Buffers: []string{}}
	if validPath(cwd) {
		r.CWD = &cwd
	}
	return r, nil
}

// tmuxTargets reads list-panes rows: session_id, window_id, pane_id, session_name, window_name,
// window_index, pane_index and pane_title, tab separated.
func tmuxTargets(rows string, current *Tmux) []Target {
	var panes []tmuxwatch.PaneRow
	for _, line := range strings.Split(rows, "\n") {
		fields := strings.Split(line, "\t")
		if len(fields) != 8 {
			continue
		}
		windowIndex, e1 := strconv.Atoi(fields[5])
		paneIndex, e2 := strconv.Atoi(fields[6])
		if e1 != nil || e2 != nil {
			continue
		}
		panes = append(panes, tmuxwatch.PaneRow{SessionID: fields[0], WindowID: fields[1], PaneID: fields[2],
			SessionName: fields[3], WindowName: fields[4], WindowIndex: windowIndex, PaneIndex: paneIndex, Title: fields[7]})
	}
	return tmuxPaneTargets(panes, current)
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
