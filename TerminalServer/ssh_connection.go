package main

import (
	"context"
	"errors"
	"os"
	"time"

	"ibudo-remote/sshclient"
)

type sshConnectionState string

const (
	sshAccepted       sshConnectionState = "accepted"
	sshStarting       sshConnectionState = "starting"
	sshAuthenticating sshConnectionState = "authenticating"
	sshConnected      sshConnectionState = "connected"
	sshDisconnecting  sshConnectionState = "disconnecting"
	sshDisconnected   sshConnectionState = "disconnected"
	sshFailed         sshConnectionState = "failed"
	sshLost           sshConnectionState = "lost"
)

type sshConnectionResource struct {
	Owner           hostIdentity `json:"owner"`
	ConnectionID    string       `json:"connectionID"`
	Generation      string       `json:"generation"`
	TerminalID      string       `json:"terminalID"`
	ProfileID       string       `json:"profileID"`
	ProfileRevision uint64       `json:"profileRevision"`
}

type sshConnectionSnapshot struct {
	Closed    bool                  `json:"closed"`
	Helper    *sshHelperSnapshot    `json:"helper,omitempty"`
	Resource  sshConnectionResource `json:"resource"`
	State     sshConnectionState    `json:"state"`
	Error     string                `json:"error,omitempty"`
	ExitCode  *int                  `json:"exitCode,omitempty"`
	StartedAt int64                 `json:"startedAt,omitempty"`
	EndedAt   int64                 `json:"endedAt,omitempty"`
}

// Mutable connection state belongs to server.mu, like terminal registration.
// A viewer owns neither the lifetime context nor the private master directory.
type sshConnection struct {
	snapshot     *sshConnectionSnapshot
	profile      sshProfile
	directory    string
	cancel       context.CancelFunc
	cwdChannel   *sshclient.CWDChannel
	helper       *sshHelperSession
	git          *hostGit
	gitSessionID string
	uploads      map[string]*sshUploadJob
}

func (s *server) restoreSSHConnectionLocked(terminalID string, snapshot *sshConnectionSnapshot) error {
	snapshot.Helper = nil
	r := snapshot.Resource
	if r.TerminalID != terminalID || !sshUUID(r.ConnectionID) || !sshUUID(r.Generation) || !sshUUID(r.ProfileID) || r.Owner.ServerID == "" || r.Owner.Epoch == "" || r.ProfileRevision == 0 || s.sshConnections[r.ConnectionID] != nil {
		return errors.New("invalid managed connection ledger")
	}
	if s.host != nil && r.Owner.ServerID != s.host.identity.ServerID {
		return errors.New("managed connection installation mismatch")
	}
	switch snapshot.State {
	case sshAccepted, sshStarting, sshAuthenticating, sshConnected, sshDisconnecting:
		snapshot.State, snapshot.Error = sshLost, "server_restarted"
	case sshDisconnected, sshFailed, sshLost:
	default:
		return errors.New("invalid managed connection state")
	}
	s.managedLedger[terminalID] = snapshot
	s.sshConnections[r.ConnectionID] = &sshConnection{snapshot: snapshot}
	return nil
}

func (s *server) sshChangedLocked(connection *sshConnection) {
	// A failed lifecycle write still leaves the pre-launch tombstone on disk.
	// A replacement reports lost, never recreates the SSH process.
	if err := s.saveLedger(); err != nil {
		connection.snapshot.Error = "state_persistence_failed"
	}
	if s.host != nil {
		s.host.invalidate()
	}
}

func (s *server) sshTerminalExitedLocked(t *terminal, code int) {
	if t.managed == nil {
		return
	}
	c := s.sshConnections[t.managed.ConnectionID]
	if c == nil || c.snapshot.Resource.Generation != t.managed.Generation {
		return
	}
	if c.cancel != nil {
		c.cancel()
	}
	if c.helper != nil {
		c.helper.close()
		c.helper = nil
	}
	c.snapshot.Helper = nil
	if c.cwdChannel != nil {
		c.cwdChannel.Clear()
		c.cwdChannel = nil
	}
	if c.snapshot.State == sshDisconnecting || code == 0 {
		c.snapshot.State = sshDisconnected
	} else {
		c.snapshot.State, c.snapshot.Error = sshFailed, "process_exited"
	}
	c.snapshot.ExitCode, c.snapshot.EndedAt = &code, time.Now().UnixMilli()
	if c.directory != "" {
		os.RemoveAll(c.directory)
		c.directory = ""
	}
	s.sshChangedLocked(c)
}

func (s *server) launchSSHConnection(c *sshConnection, cols, rows int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if c.snapshot.State != sshAccepted {
		return
	}
	c.snapshot.State = sshStarting
	s.sshChangedLocked(c)
	channel, err := sshclient.NewCWDChannel()
	if err != nil {
		c.snapshot.State, c.snapshot.Error = sshFailed, "launch_failed"
		s.sshChangedLocked(c)
		return
	}
	c.cwdChannel = channel
	command, directory, err := sshOwnerCommand(c.profile, channel.Locator())
	if err != nil {
		c.snapshot.State, c.snapshot.Error, c.snapshot.EndedAt = sshFailed, "launch_failed", time.Now().UnixMilli()
		c.cwdChannel.Clear()
		c.cwdChannel = nil
		s.sshChangedLocked(c)
		return
	}
	c.directory = directory
	r := c.snapshot.Resource
	ref := &managedTerminalReference{r.ConnectionID, r.Generation}
	_, err = s.startTerminalLocked(request{TerminalID: r.TerminalID}, cols, rows, command, ref)
	if err != nil {
		os.RemoveAll(directory)
		c.directory = ""
		c.snapshot.State, c.snapshot.Error, c.snapshot.EndedAt = sshFailed, "launch_failed", time.Now().UnixMilli()
		c.cwdChannel.Clear()
		c.cwdChannel = nil
		s.sshChangedLocked(c)
		return
	}
	c.snapshot.State, c.snapshot.StartedAt = sshAuthenticating, time.Now().UnixMilli()
	ctx, cancel := context.WithCancel(context.Background())
	c.cancel = cancel
	s.sshChangedLocked(c)
	go s.observeSSHAuthentication(ctx, c, directory)
}

func (s *server) observeSSHAuthentication(ctx context.Context, c *sshConnection, directory string) {
	ticker := time.NewTicker(50 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			if _, err := os.Stat(directory + "/authenticated"); err != nil {
				continue
			}
			s.mu.Lock()
			if c.snapshot.State == sshAuthenticating {
				c.snapshot.State = sshConnected
				s.sshChangedLocked(c)
				go s.startSSHHelpers(ctx, c, directory)
			}
			s.mu.Unlock()
			return
		}
	}
}
