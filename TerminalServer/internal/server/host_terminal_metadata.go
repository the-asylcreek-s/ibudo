package server

import (
	"path/filepath"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/rivo/uniseg"
)

type terminalMetadata struct {
	CWD   string `json:"cwd,omitempty"`
	Title string `json:"title,omitempty"`
	// CommandsFinished counts the commands a tmux pane in this terminal finished (OSC 133;D), for
	// as long as the terminal lives. Only the server writes it; a PTY report never does.
	CommandsFinished uint64 `json:"commandsFinished,omitempty"`
}

// recordCommandsFinished adds the finished commands of tmux panes shown in the local terminal t
// that are pending since the last call.
func (s *server) recordCommandsFinished(t *terminal) {
	s.mu.Lock()
	defer s.mu.Unlock()
	finished := t.commandsFinishedPending.Swap(0)
	if finished == 0 || s.terminals[t.id] != t || t.managed != nil {
		return
	}
	if s.terminalMetadata == nil {
		s.terminalMetadata = make(map[string]terminalMetadata)
	}
	metadata := s.terminalMetadata[t.id]
	metadata.CommandsFinished += finished
	s.terminalMetadata[t.id] = metadata
	s.markMetadataDirtyLocked()
	s.invalidateMetadataLocked()
}

// publishTerminalMetadata records the terminal's latest metadata. Callers race to publish, but
// each reads the latest value under publishMu, so the last record is never stale.
func (s *server) publishTerminalMetadata(t *terminal) {
	t.publishMu.Lock()
	defer t.publishMu.Unlock()
	t.mu.Lock()
	report, titleReported := t.metadata, t.titleReported
	t.mu.Unlock()
	s.recordTerminalMetadata(t, report, titleReported)
}

func (s *server) recordTerminalMetadata(t *terminal, report terminalMetadata, titleReported bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.terminals[t.id] != t {
		return
	}
	previous := s.terminalMetadata[t.id]
	if t.managed == nil {
		if path := uploadReportedPath(report.CWD); filepath.IsAbs(path) && utf8.ValidString(path) &&
			!strings.ContainsFunc(path, unicode.IsControl) && isAbsoluteDirectory(path) {
			previous.CWD = path
		}
		home, _ := s.userHomeDir()
		report.Title = acceptedProgramTitle(report.Title, home, t.cmd.Dir, previous.CWD)
	} else {
		c := s.sshConnections[t.managed.ConnectionID]
		if c == nil || c.snapshot.Closed || c.snapshot.PaneID == "" ||
			c.snapshot.Resource.Generation != t.managed.Generation {
			return
		}
		report.Title = acceptedProgramTitle(report.Title, "")
	}
	if titleReported {
		previous.Title = report.Title
	}
	if previous == s.terminalMetadata[t.id] {
		return
	}
	if s.terminalMetadata == nil {
		s.terminalMetadata = make(map[string]terminalMetadata)
	}
	s.terminalMetadata[t.id] = previous
	s.markMetadataDirtyLocked()
	s.invalidateMetadataLocked()
}

// acceptedProgramTitle cleans a reported title. It is empty for one that only names the folder,
// which is what a terminal without a title shows anyway.
func acceptedProgramTitle(report, home string, directories ...string) string {
	title := strings.TrimSpace(strings.Map(func(r rune) rune {
		if unicode.IsControl(r) {
			return -1
		}
		return r
	}, report))
	for _, dir := range directories {
		if title == dir || (home != "" && ((dir == home && title == "~") ||
			(strings.HasPrefix(dir, home+"/") && title == "~"+strings.TrimPrefix(dir, home)))) {
			return ""
		}
	}
	graphemes := uniseg.NewGraphemes(title)
	for count := 0; graphemes.Next(); count++ {
		if count == 160 {
			start, _ := graphemes.Positions()
			return title[:start]
		}
	}
	return title
}
