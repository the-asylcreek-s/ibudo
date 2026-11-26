package remotetool

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"ibudo-remote/internal/remotecwd"
	"io"
	"net"
	"os"
	"os/exec"
	"strings"
	"syscall"
	"time"
)

func (s *Service) Action(r Request) error {
	s.mu.Lock()
	s.expire()
	e := s.actionEntry(r)
	if e == nil {
		s.mu.Unlock()
		return errors.New("stale_tool_identity")
	}
	copy := *e
	channel := s.channel
	tmuxSocket := ""
	if e.registration.TmuxPaneID != "" {
		for _, candidate := range s.entries {
			if candidate.registration.Tmux != nil && candidate.registration.Tmux.PaneID == e.registration.TmuxPaneID {
				if tmuxSocket != "" {
					s.mu.Unlock()
					return errors.New("ambiguous_tool_owner")
				}
				tmuxSocket = candidate.socketPath
			}
		}
	}
	s.mu.Unlock()
	if copy.registration.TmuxPaneID != "" {
		home, err := remotecwd.UserHome()
		if err != nil {
			return err
		}
		value, err := tmuxPaneChannel(home, tmuxSocket, copy.registration.TmuxPaneID)
		if err != nil {
			return errors.New("stale_tool_identity")
		}
		live, err := remotecwd.ParseChannel(value)
		if err != nil || live != channel {
			return errors.New("stale_tool_identity")
		}
	}
	err := executeAction(&copy, r, "")
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.entries[r.RegistrationID] != e || !s.now().Before(e.expires) {
		return errors.New("stale_tool_identity")
	}
	return err
}
func (s *Service) actionEntry(r Request) *entry {
	e := s.entries[r.RegistrationID]
	if !s.configured || r.Address.SessionAddress != s.address || e == nil || e.registration.Address != r.Address ||
		e.registration.CapabilityID != r.CapabilityID || e.registration.RegistrationGeneration != r.RegistrationGeneration {
		return nil
	}
	return e
}

func executeAction(e *entry, r Request, root string) error {
	if r.ClientID != "" || r.Sequence != 0 || r.CWD != nil || r.CurrentFile != nil || len(r.Buffers) > 0 || r.Tmux != nil || r.SocketPath != "" || r.RPCPath != "" {
		return errors.New("invalid_tool_message")
	}
	switch r.Method {
	case "tool.tmux.select":
		if r.Address.ToolKind != "tmux" || r.AbsoluteRemotePath != "" || r.OpenMode != "" {
			return errors.New("invalid_tool_action")
		}
		found := false
		for _, t := range e.registration.Tmux.Targets {
			if t.Kind == r.TargetKind && t.ID == r.TargetID {
				found = true
			}
		}
		if !found || !ownedSocket(e.socketPath) {
			return errors.New("invalid_tool_target")
		}
		return selectTmuxClient(e, r)

	case "tool.nvim.open":
		if r.Address.ToolKind != "nvim" || r.TargetKind != "" || r.TargetID != "" || !validPath(r.AbsoluteRemotePath) || !ownedSocket(e.rpcPath) {
			return errors.New("invalid_tool_target")
		}
		trusted := e.registration.CurrentFile != nil && *e.registration.CurrentFile == r.AbsoluteRemotePath
		for _, p := range e.registration.Buffers {
			if p == r.AbsoluteRemotePath {
				trusted = true
			}
		}
		if !trusted {
			canonical, ok := rootedFile(root, r.AbsoluteRemotePath)
			if !ok {
				return errors.New("untrusted_remote_path")
			}
			r.AbsoluteRemotePath = canonical
		}
		if r.OpenMode == "" {
			r.OpenMode = "current_window"
		}
		if r.OpenMode != "current_window" && r.OpenMode != "vertical_split" && r.OpenMode != "horizontal_split" {
			return errors.New("invalid_tool_action")
		}
		return openNvim(e.rpcPath, r.AbsoluteRemotePath, r.OpenMode)
	default:
		return errors.New("unsupported_method")
	}
}
func selectTmuxClient(e *entry, r Request) error {
	executable, err := tmuxExecutable(exec.LookPath)
	if err != nil {
		return errors.New("tool_action_failed")
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	run := func(args ...string) (string, error) {
		var output boundedOutput
		cmd := exec.CommandContext(ctx, executable, append([]string{"-u", "-S", e.socketPath}, args...)...)
		cmd.Stdout = &output
		cmd.Stderr = io.Discard
		if err := cmd.Run(); err != nil {
			return "", errors.New("tool_action_failed")
		}
		return strings.TrimSpace(output.String()), nil
	}
	rows, err := run("list-panes", "-a", "-F", "#{session_id}\t#{window_id}\t#{pane_id}\t#{window_active}\t#{pane_active}")
	if err != nil {
		return err
	}
	index := 0
	switch r.TargetKind {
	case "session":
		index = 0
	case "window":
		index = 1
	case "pane":
		index = 2
	default:
		return errors.New("invalid_tool_action")
	}
	var fields []string
	for _, line := range strings.Split(rows, "\n") {
		candidate := strings.Split(line, "\t")
		if len(candidate) != 5 || !validID(candidate[0], '$') || !validID(candidate[1], '@') || !validID(candidate[2], '%') {
			return errors.New("invalid_tool_target")
		}
		if candidate[index] != r.TargetID {
			continue
		}
		if r.TargetKind == "session" && (candidate[3] != "1" || candidate[4] != "1") || r.TargetKind == "window" && candidate[4] != "1" {
			continue
		}
		if fields == nil || candidate[0] == e.registration.Tmux.SessionID && fields[0] != e.registration.Tmux.SessionID {
			fields = candidate
		}
	}
	if fields == nil {
		return errors.New("invalid_tool_target")
	}
	target := strings.Join(fields[:3], "\t")
	qualified := fields[0] + ":" + fields[1] + "." + fields[2]
	if _, err := run("switch-client", "-E", "-c", e.clientID, "-t", qualified); err != nil {
		return err
	}
	current, err := run("list-clients", "-F", tmuxClientFormat)
	if err != nil {
		return err
	}
	actual, err := owningTmuxClientFields(current, e.clientID)
	if err != nil {
		return err
	}
	if strings.Join(actual[1:4], "\t") != target {
		return errors.New("tool_action_failed")
	}
	return nil
}

const tmuxClientFormat = "#{client_tty}\t#{pid}\t#{session_id}\t#{window_id}\t#{pane_id}\t#{pane_current_path}"

func owningTmuxClientFields(output, client string) ([]string, error) {
	var found []string
	for _, line := range strings.Split(output, "\n") {
		fields := strings.Split(line, "\t")
		if len(fields) != 6 {
			return nil, errors.New("tmux_unavailable")
		}
		if fields[0] != client {
			continue
		}
		if found != nil || !text(fields[1]) || !validID(fields[2], '$') || !validID(fields[3], '@') || !validID(fields[4], '%') {
			return nil, errors.New("tmux_unavailable")
		}
		found = fields[1:]
	}
	if found == nil {
		return nil, errors.New("tmux_unavailable")
	}
	return found, nil
}

func tmuxExecutable(lookup func(string) (string, error)) (string, error) {
	for _, candidate := range []string{"tmux", "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"} {
		if executable, err := lookup(candidate); err == nil {
			return executable, nil
		}
	}
	return "", errors.New("tool_unavailable")
}

func ownedSocket(path string) bool {
	info, err := os.Lstat(path)
	if err != nil || info.Mode()&os.ModeSocket == 0 {
		return false
	}
	st, ok := info.Sys().(*syscall.Stat_t)
	return ok && st.Uid == uint32(os.Geteuid())
}
func packString(b *bytes.Buffer, s string) {
	if len(s) < 32 {
		b.WriteByte(0xa0 | byte(len(s)))
	} else {
		b.WriteByte(0xda)
		_ = binary.Write(b, binary.BigEndian, uint16(len(s)))
	}
	b.WriteString(s)
}
func openNvim(socket, path, mode string) error {
	connection, err := net.DialTimeout("unix", socket, time.Second)
	if err != nil {
		return errors.New("tool_action_failed")
	}
	defer connection.Close()
	_ = connection.SetDeadline(time.Now().Add(time.Second))
	var b bytes.Buffer
	b.Write([]byte{0x94, 0, 1})
	packString(&b, "nvim_exec_lua")
	b.WriteByte(0x92)
	packString(&b, `local p,m=...; local c=({current_window='edit',vertical_split='vsplit',horizontal_split='split'})[m]; vim.api.nvim_cmd({cmd=c,args={p},magic={file=false,bar=false}},{}); return true`)
	b.WriteByte(0x92)
	packString(&b, path)
	packString(&b, mode)
	if _, err := connection.Write(b.Bytes()); err != nil {
		return errors.New("tool_action_failed")
	}
	response := make([]byte, 5)
	if _, err := io.ReadFull(connection, response); err != nil || !bytes.Equal(response, []byte{0x94, 1, 1, 0xc0, 0xc3}) {
		return errors.New("tool_action_failed")
	}
	return nil
}
