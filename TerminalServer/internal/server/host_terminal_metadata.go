package server

import (
	"log"
	"os"
	"path/filepath"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/rivo/uniseg"

	"ibudo-terminal-server/internal/hostapi"
)

type terminalMetadata struct {
	CWD   string `json:"cwd,omitempty"`
	Title string `json:"title,omitempty"`
}

func (s *server) recordTerminalMetadata(t *terminal, report terminalMetadata) {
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
		home, _ := os.UserHomeDir()
		report.Title = acceptedProgramTitle(report.Title, home, t.cmd.Dir, previous.CWD)
	} else {
		c := s.sshConnections[t.managed.ConnectionID]
		if c == nil || c.snapshot.Closed || c.snapshot.PaneID == "" ||
			c.snapshot.Resource.Generation != t.managed.Generation {
			return
		}
		report.Title = acceptedProgramTitle(report.Title, "")
	}
	if report.Title != "" {
		previous.Title = report.Title
	}
	if previous == s.terminalMetadata[t.id] {
		return
	}
	if s.terminalMetadata == nil {
		s.terminalMetadata = make(map[string]terminalMetadata)
	}
	s.terminalMetadata[t.id] = previous
	if err := s.saveLedger(); err != nil {
		log.Printf("terminal metadata ledger write failed: %v", err)
	}
	s.host.invalidate(hostapi.DomainSession)
}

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
