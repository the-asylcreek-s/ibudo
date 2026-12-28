package server

import (
	"context"
	"errors"
	"os"
	"time"

	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/git"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

type sshConnectionState string

// sshd closes a connection still unauthenticated after LoginGraceTime (120s by
// default), but local ssh keeps blocking on the TTY, so the pane would look live.
const sshAuthenticationDeadline = 120 * time.Second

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
	OperationID     string           `json:"operationID,omitempty"`
	Owner           hostapi.Identity `json:"owner"`
	ConnectionID    string           `json:"connectionID"`
	Generation      string           `json:"generation"`
	TerminalID      string           `json:"terminalID"`
	ProfileID       string           `json:"profileID"`
	ProfileRevision uint64           `json:"profileRevision"`
}

type sshConnectionSnapshot struct {
	StartupMilestones []string              `json:"startupMilestones,omitempty"`
	PaneID            string                `json:"paneID,omitempty"`
	Closed            bool                  `json:"closed"`
	Helper            *sshHelperSnapshot    `json:"helper,omitempty"`
	Resource          sshConnectionResource `json:"resource"`
	State             sshConnectionState    `json:"state"`
	Error             string                `json:"error,omitempty"`
	ExitCode          *int                  `json:"exitCode,omitempty"`
	StartedAt         int64                 `json:"startedAt,omitempty"`
	EndedAt           int64                 `json:"endedAt,omitempty"`
	// Folder is where the remote session starts ("" for home), then the last one it reported.
	Folder string `json:"folder,omitempty"`
}

func (snapshot *sshConnectionSnapshot) recordStartupMilestone(stage string) {
	for _, recorded := range snapshot.StartupMilestones {
		if recorded == stage {
			return
		}
	}
	snapshot.StartupMilestones = append(snapshot.StartupMilestones, stage)
}

func (snapshot sshConnectionSnapshot) isDown() bool {
	return snapshot.State == sshFailed || snapshot.State == sshLost || snapshot.State == sshDisconnected
}

// Mutable connection state belongs to server.mu, like terminal registration.
// A viewer owns neither the lifetime context nor the private master directory.
type sshConnection struct {
	activityConnected                             bool
	activityState                                 sshConnectionState
	activityHelperGeneration, activityHelperState string
	snapshot                                      *sshConnectionSnapshot
	profile                                       sshprofile.Profile
	directory                                     string
	cancel                                        context.CancelFunc
	cwdChannel                                    *sshclient.CWDChannel
	startHelpers                                  func()
	helper                                        *sshHelperSession
	git                                           *git.Service
	gitSessionID                                  string
	retiredGit                                    map[string]*git.Service
	retiredGitOrder                               []string
	uploads                                       map[string]*sshUploadJob
	pastes                                        map[string]*sshPasteDirectory
	pasteCleanupDone                              chan struct{}
	relays                                        int
	rowWritten                                    sshRowProjection // what the pane row shows; the writer's, under server.mu
}

func (s *server) restoreSSHConnectionLocked(terminalID string, snapshot *sshConnectionSnapshot) error {
	snapshot.Helper = nil
	r := snapshot.Resource
	if r.TerminalID != terminalID || !hostapi.ValidUUID(r.ConnectionID) || !hostapi.ValidUUID(r.Generation) || !hostapi.ValidUUID(r.ProfileID) || r.Owner.ServerID == "" || r.Owner.Epoch == "" || r.ProfileRevision == 0 || s.sshConnections[r.ConnectionID] != nil {
		return errors.New("invalid managed connection ledger")
	}
	if s.host != nil && r.Owner.ServerID != s.host.identity.ServerID {
		return errors.New("managed connection installation mismatch")
	}
	wasLive := false
	switch snapshot.State {
	case sshAccepted, sshStarting, sshAuthenticating, sshConnected, sshDisconnecting:
		wasLive = true
		snapshot.State, snapshot.Error = sshLost, "server_restarted"
	case sshDisconnected, sshFailed, sshLost:
	default:
		return errors.New("invalid managed connection state")
	}
	s.managedLedger[terminalID] = snapshot
	c := &sshConnection{snapshot: snapshot}
	s.sshConnections[r.ConnectionID] = c
	if wasLive {
		s.recordSSHConnectionOwnerEvent(c)
	}
	return nil
}

func (s *server) sshChangedLocked(connection *sshConnection) {
	switch connection.snapshot.State {
	case sshStarting:
		connection.snapshot.recordStartupMilestone("connecting")
	case sshAuthenticating:
		connection.snapshot.recordStartupMilestone("authenticating")
	}
	// A failed lifecycle write still leaves the pre-launch tombstone on disk.
	// A replacement reports lost, never recreates the SSH process.
	if err := s.saveLedger(); err != nil {
		connection.snapshot.Error = "state_persistence_failed"
	}
	s.recordSSHConnectionOwnerEvent(connection)
	if s.host != nil {
		s.host.invalidate(hostapi.DomainSSHConnections)
		s.host.wakeSSHRows()
	}
}

// Requires server.mu.
func (c *sshConnection) takeSSHPastePathsLocked() []string {
	var paths []string
	for id, entry := range c.pastes {
		if entry.completed == "" && validSSHPastePath(entry.directory, id) {
			paths = append(paths, sshPasteQuote(entry.directory))
		}
	}
	c.pastes = nil
	return paths
}

func (s *server) sshTerminalExitedLocked(t *terminal, code int) {
	if t.managed == nil {
		return
	}
	c := s.sshConnections[t.managed.ConnectionID]
	if c == nil || c.snapshot.Resource.Generation != t.managed.Generation {
		return
	}
	c.pastes = nil
	if c.cancel != nil {
		c.cancel()
	}
	if c.helper != nil {
		c.helper.close()
		c.helper = nil
	}
	if c.snapshot.Helper != nil {
		lost := *c.snapshot.Helper
		lost.State = "lost"
		if c.snapshot.State == sshDisconnecting || c.snapshot.Closed || code == 0 {
			lost.State = "ended"
		}
		s.recordSSHHelperOwnerEvent(c, lost)
	}
	c.snapshot.Helper = nil
	if c.cwdChannel != nil {
		c.cwdChannel.Clear()
		c.cwdChannel = nil
	}
	if c.snapshot.State == sshDisconnecting || code == 0 {
		c.snapshot.State = sshDisconnected
	} else {
		c.snapshot.State = sshFailed
		if c.snapshot.Error != "authentication_timeout" {
			c.snapshot.Error = "process_exited"
		}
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
	if c.snapshot.Closed || c.snapshot.State != sshAccepted {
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
	command, directory, err := sshprofile.OwnerCommand(c.profile, channel.Locator(), s.helperDigests, c.snapshot.Folder)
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
	_, err = s.startTerminalLocked(request{TerminalID: r.TerminalID}, cols, rows, command, ref, nil)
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
	limit := s.sshAuthenticationDeadline
	if limit <= 0 {
		limit = sshAuthenticationDeadline
	}
	deadline := time.NewTimer(limit)
	defer deadline.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-deadline.C:
			s.mu.Lock()
			defer s.mu.Unlock()
			if ctx.Err() != nil || c.snapshot.State != sshAuthenticating {
				return
			}
			// Not sshDisconnecting: the exit must land as failed and keep the pane.
			c.snapshot.Error = "authentication_timeout"
			if t := s.terminals[c.snapshot.Resource.TerminalID]; t != nil {
				t.mu.Lock()
				t.terminate()
				t.mu.Unlock()
			}
			return
		case <-ticker.C:
			if _, err := os.Stat(directory + "/authenticated"); err != nil {
				continue
			}
			s.mu.Lock()
			if c.snapshot.State == sshAuthenticating {
				c.snapshot.State = sshConnected
				if t := s.terminals[c.snapshot.Resource.TerminalID]; t != nil {
					t.mu.Lock()
					if t.program != nil {
						t.program.signingIn = false
					}
					t.mu.Unlock()
				}
				s.sshChangedLocked(c)
				c.startHelpers = func() { s.startSSHHelpers(ctx, c, directory) }
				go c.startHelpers()
			}
			s.mu.Unlock()
			return
		}
	}
}
