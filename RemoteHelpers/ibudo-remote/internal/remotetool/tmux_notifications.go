package remotetool

import (
	"bufio"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"

	"ibudo-remote/internal/remotecwd"
	"ibudo-remote/terminalnotification"
)

type tmuxNotifications struct {
	root string
	emit func(string, any) bool

	mu     sync.Mutex
	stream *tmuxNotificationStream
}

type tmuxNotificationStream struct {
	client  HostTmuxClient
	address SessionAddress
	cancel  context.CancelFunc
	covered bool
}

// EnableTmuxNotifications is called before the ingress starts accepting requests.
func (s *Service) EnableTmuxNotifications(root string, emit func(string, any) bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.tmuxNotifications = &tmuxNotifications{root: root, emit: emit}
}

// A primary helper owns one SSH TTY. Wait for an unambiguous registration
// before opening a control client and withdraw it on expiry or shutdown.
func (s *Service) publishTmuxNotifications() {
	if s.tmuxNotifications == nil {
		return
	}
	var client HostTmuxClient
	for _, e := range s.entries {
		tmux := e.registration.Tmux
		if tmux == nil {
			continue
		}
		pid, err := strconv.Atoi(tmux.ServerID)
		if client != (HostTmuxClient{}) || err != nil || pid <= 1 {
			client = HostTmuxClient{}
			break
		}
		client = HostTmuxClient{e.socketPath, pid, tmux.SessionID, e.clientID}
	}
	s.tmuxNotifications.update(client, s.address, s.channel)
}

func (n *tmuxNotifications) update(client HostTmuxClient, address SessionAddress, channel remotecwd.Channel) {
	n.mu.Lock()
	defer n.mu.Unlock()
	if stream := n.stream; stream != nil {
		if stream.client == client && stream.address == address {
			return
		}
		n.stop(stream)
	}
	if client == (HostTmuxClient{}) {
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	stream := &tmuxNotificationStream{client: client, address: address, cancel: cancel}
	n.stream = stream
	go n.run(ctx, stream, channel)
}

// stop requires n.mu.
func (n *tmuxNotifications) stop(stream *tmuxNotificationStream) {
	stream.cancel()
	if n.stream == stream {
		if stream.covered {
			n.sendCoverage(stream, false)
		}
		n.stream = nil
	}
}

func (n *tmuxNotifications) sendCoverage(stream *tmuxNotificationStream, covered bool) bool {
	return n.emit(TmuxNotificationCoveragePrefix+rand.Text(), TmuxNotificationCoverage{
		Method: TmuxNotificationCoverageMethod, Address: stream.address, Covered: covered,
	})
}

func (n *tmuxNotifications) run(ctx context.Context, stream *tmuxNotificationStream, channel remotecwd.Channel) {
	defer func() {
		n.mu.Lock()
		defer n.mu.Unlock()
		n.stop(stream)
	}()
	client := stream.client
	binary, err := tmuxResolver().Tmux(ctx, client.ServerPID)
	if err != nil || !n.ownsClient(client, channel) {
		return
	}
	directory := filepath.Join(n.root, "tmux-notification-observers")
	if !secureAsset(n.root, true) || privateDirectory(directory) != nil {
		return
	}
	lock, err := os.OpenFile(tmuxObserverLock(directory, client.SocketPath, client.TTY), os.O_CREATE|os.O_RDWR|syscall.O_NOFOLLOW, 0600)
	if err != nil {
		return
	}
	defer lock.Close()

	cmd := exec.CommandContext(ctx, binary, "-u", "-S", client.SocketPath, "-C", "attach-session", "-t", client.SessionID, "-E", "-f", "ignore-size")
	cmd.Env = slices.DeleteFunc(cmd.Environ(), func(entry string) bool {
		return strings.HasPrefix(entry, "TMUX=") || strings.HasPrefix(entry, "TMUX_PANE=")
	})
	input, err := cmd.StdinPipe()
	if err != nil {
		return
	}
	defer input.Close()
	output, err := cmd.StdoutPipe()
	if err != nil {
		return
	}
	defer output.Close()
	if cmd.Start() != nil {
		return
	}
	defer func() {
		stream.cancel()
		_ = cmd.Wait()
	}()
	readTmuxNotifications(output, client.SessionID, func() bool {
		n.mu.Lock()
		defer n.mu.Unlock()
		if n.stream != stream || syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB) != nil {
			return false
		}
		stream.covered = n.sendCoverage(stream, true)
		return stream.covered
	}, func(pane, title, body string) {
		if ctx.Err() != nil {
			return
		}
		owns, active := tmuxNotificationOwner(directory, client, pane)
		n.mu.Lock()
		defer n.mu.Unlock()
		if owns && n.stream == stream {
			id := rand.Text()
			n.emit(TmuxNotificationPrefix+id, TmuxNotification{
				Method: TmuxNotificationMethod, Address: stream.address, OccurrenceID: id,
				TmuxPaneID: pane, Title: title, Body: body, Active: active,
			})
		}
	})
}

func (n *tmuxNotifications) ownsClient(client HostTmuxClient, channel remotecwd.Channel) bool {
	if !ownedSocket(client.SocketPath) {
		return false
	}
	pid, err := tmuxClientPID(client.SocketPath, client.TTY)
	if err != nil {
		return false
	}
	for _, dual := range []bool{true, false} {
		route, err := readTTYRouteInRoot(n.root, client.TTY, pid, dual)
		if err != nil {
			continue
		}
		derived, err := DeriveChannel(route.Channel)
		if err != nil {
			continue
		}
		toolChannel, err := remotecwd.ParseChannel(derived)
		if err == nil && channel.EqualLocator(toolChannel.LocatorHex()) {
			return true
		}
	}
	return false
}

func readTmuxNotifications(output io.Reader, session string, ready func() bool, emit func(string, string, string)) {
	parsers := make(map[string]*terminalnotification.Parser)
	lines := bufio.NewScanner(output)
	lines.Buffer(make([]byte, 8192), 1<<20)
	inResponse, observing := false, false
	for lines.Scan() {
		kind, value, _ := strings.Cut(lines.Text(), " ")
		switch kind {
		case "%begin":
			inResponse = true
		case "%end", "%error":
			inResponse = false
		case "%exit":
			return
		case "%session-changed":
			current, _, _ := strings.Cut(value, " ")
			if !inResponse && current == session && !observing {
				observing = ready()
				if !observing {
					return
				}
			}
		case "%output":
			pane, escaped, ok := strings.Cut(value, " ")
			if inResponse || !observing || !ok || !validID(pane, '%') {
				continue
			}
			parser := parsers[pane]
			if parser == nil {
				parser = terminalnotification.NewTmuxParser()
			}
			parser.Consume(terminalnotification.DecodeTmuxOutput(escaped), func(title, body string) {
				emit(pane, title, body)
			})
			if parser.Idle() {
				delete(parsers, pane)
			} else {
				parsers[pane] = parser
			}
		}
	}
}

func tmuxObserverLock(directory, socket, tty string) string {
	key := sha256.Sum256([]byte(socket + "\x00" + tty))
	return filepath.Join(directory, fmt.Sprintf("%x", key))
}

func tmuxObserverReady(directory, socket, tty string) bool {
	lock, err := os.OpenFile(tmuxObserverLock(directory, socket, tty), os.O_RDONLY|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return false
	}
	defer lock.Close()
	err = syscall.Flock(int(lock.Fd()), syscall.LOCK_SH|syscall.LOCK_NB)
	return err == syscall.EWOULDBLOCK
}

// Different primary helpers can see the same output through separate clients,
// including panes linked into multiple sessions. Elect one live observer by
// TTY, independently of focus, so all observers agree even when focus changes.
func tmuxNotificationOwner(directory string, client HostTmuxClient, pane string) (owns, active bool) {
	rows, err := tmuxOutputForServer(client.ServerPID, "-S", client.SocketPath,
		"list-clients", "-F", "client\t#{pid}\t#{client_control_mode}\t#{client_tty}\t#{session_id}\t#{pane_id}",
		";", "list-panes", "-a", "-F", "pane\t#{pane_id}\t#{session_id}")
	if err != nil {
		return false, false
	}
	return selectTmuxNotificationOwner(rows, client, pane, func(tty string) bool {
		return tmuxObserverReady(directory, client.SocketPath, tty)
	})
}

func selectTmuxNotificationOwner(rows string, client HostTmuxClient, pane string, ready func(string) bool) (owns, active bool) {
	sessions := make(map[string]bool)
	serverPID := strconv.Itoa(client.ServerPID)
	for row := range strings.SplitSeq(rows, "\n") {
		fields := strings.Split(row, "\t")
		if len(fields) == 3 && fields[0] == "pane" && fields[1] == pane {
			sessions[fields[2]] = true
		}
	}
	winner := ""
	for row := range strings.SplitSeq(rows, "\n") {
		fields := strings.Split(row, "\t")
		if len(fields) != 6 || fields[0] != "client" || fields[1] != serverPID || fields[2] != "0" || !sessions[fields[4]] {
			continue
		}
		tty := fields[3]
		if tty == client.TTY && fields[4] != client.SessionID {
			return false, false
		}
		if validPath(tty) && (winner == "" || tty < winner) && ready(tty) {
			winner, active = tty, fields[5] == pane
		}
	}
	return winner == client.TTY, active
}
