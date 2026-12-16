package remotetool

import (
	"errors"
	"os"
	"strconv"
	"strings"

	"ibudo-remote/tmuxwatch"
)

// tmuxContext reads the registration context of the tmux client on tty from the server named by $TMUX.
func tmuxContext(client string) (Request, error) {
	socket := strings.Split(os.Getenv("TMUX"), ",")[0]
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
	r := Request{SocketPath: socket, ClientID: client, Tmux: tmux, Buffers: []string{}}
	if cwd := fields[4]; validPath(cwd) {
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
