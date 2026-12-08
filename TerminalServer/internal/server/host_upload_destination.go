package server

import (
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"unicode"
	"unicode/utf8"
)

type uploadDestination struct {
	Home      string `json:"home"`
	Directory string `json:"directory"`
	Source    string `json:"source"`
}

// lockUploadTerminal fences both exit and removal during publication.
func (s *server) lockUploadTerminal(id string, expected *terminal) (*terminal, func()) {
	s.mu.Lock()
	term := s.terminals[id]
	if term == nil || (expected != nil && term != expected) {
		s.mu.Unlock()
		return nil, nil
	}
	term.mu.Lock()
	unlock := func() { term.mu.Unlock(); s.mu.Unlock() }
	if term.managed != nil || term.closed || term.exited {
		unlock()
		return nil, nil
	}
	return term, unlock
}

func (s *server) uploadDestination(id string) (any, string) {
	term, unlock := s.lockUploadTerminal(id, nil)
	if term == nil {
		return nil, "terminal_unavailable"
	}
	report, dir := term.emu.PWDReport(), term.cmd.Dir
	unlock()

	home, err := os.UserHomeDir()
	if err != nil {
		return nil, "unavailable"
	}
	result := uploadDestination{Home: home, Source: "launch"}
	if report != "" {
		result.Source = "osc7"
		dir = uploadReportedPath(report)
	}
	result.Directory = resolveUploadDirectory(dir)
	if result.Directory == "" {
		result.Source = "unusable"
	}
	return result, ""
}

func uploadReportedPath(report string) string {
	if filepath.IsAbs(report) {
		return report
	}
	if rest, ok := strings.CutPrefix(report, "kitty-shell-cwd://"); ok {
		host, path, ok := strings.Cut(rest, "/")
		if ok && localUploadHost(host) {
			return "/" + path
		}
		return ""
	}
	u, err := url.Parse(report)
	if err != nil || u.Scheme != "file" || u.User != nil || u.Opaque != "" ||
		u.ForceQuery || u.RawQuery != "" || strings.Contains(report, "#") {
		return ""
	}
	if !localUploadHost(u.Host) {
		return ""
	}
	return u.Path
}

func localUploadHost(host string) bool {
	hostname, _ := os.Hostname()
	return host == "" || strings.EqualFold(host, "localhost") || strings.EqualFold(host, hostname)
}

func resolveUploadDirectory(path string) string {
	if !filepath.IsAbs(path) || !utf8.ValidString(path) || strings.ContainsFunc(path, unicode.IsControl) {
		return ""
	}
	resolved, err := filepath.EvalSymlinks(path)
	if err != nil {
		return ""
	}
	info, err := os.Stat(resolved)
	if err != nil || !info.IsDir() || !utf8.ValidString(resolved) || strings.ContainsFunc(resolved, unicode.IsControl) {
		return ""
	}
	return resolved
}
