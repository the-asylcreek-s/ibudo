package server

import (
	"context"
	"encoding/json"
	"regexp"
	"strings"
	"sync"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

// Only the owner can name a directory for removal; callers hold an opaque ID.
type sshPasteDirectory struct {
	mu        sync.Mutex
	sessionID string
	// Mutations hold both locks. Teardown reads under server.mu alone.
	directory string
	completed string
	finished  time.Time
}
type sshPasteResult struct {
	ID        string `json:"id"`
	Directory string `json:"directory,omitempty"`
}
type sshPasteRun func(context.Context, sshprofile.Profile, string, string, []byte) ([]byte, error)

func (h *hostServices) executeSSHPaste(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	return h.executeSSHPasteWithRunner(ctx, method, payload, runSSHHelper)
}

func (h *hostServices) executeSSHPasteWithRunner(ctx context.Context, method string, payload json.RawMessage, run sshPasteRun) (any, string) {
	var request struct {
		ConnectionID string `json:"connectionID"`
		Generation   string `json:"generation"`
		SessionID    string `json:"sessionID"`
		ID           string `json:"id,omitempty"`
	}
	if hostapi.Decode(payload, &request) != nil {
		return nil, "invalid_request"
	}
	ref := sshTransferSession{ConnectionID: request.ConnectionID, Generation: request.Generation, SessionID: request.SessionID}
	c, helper, _, code := h.transferSession(ref)
	if code != "" {
		return nil, code
	}
	s := h.owner
	switch method {
	case "ssh.paste.create":
		if request.ID != "" {
			return nil, "invalid_request"
		}
		id, err := hostapi.NewUUID()
		if err != nil {
			return nil, "unavailable"
		}
		entry := &sshPasteDirectory{sessionID: request.SessionID}
		entry.mu.Lock()
		defer entry.mu.Unlock()
		s.mu.Lock()
		if c.snapshot.State != sshConnected || c.pasteCleanupDone != nil {
			s.mu.Unlock()
			return nil, "helper_unavailable"
		}
		active := 0
		for _, paste := range c.pastes {
			if paste.completed == "" {
				active++
			}
		}
		if active >= 8 {
			s.mu.Unlock()
			return nil, "busy"
		}
		if c.pastes == nil {
			c.pastes = map[string]*sshPasteDirectory{}
		}
		c.pastes[id] = entry
		directory := c.directory
		s.mu.Unlock()
		remove := func() { s.mu.Lock(); delete(c.pastes, id); s.mu.Unlock() }
		// The sweep runs detached so that it can neither delay nor fail this paste.
		script := "set -eu; umask 077; { " + sshPasteSweep("/tmp") + "; } </dev/null >/dev/null 2>&1 & dir=; cleanup() { [ -z \"$dir\" ] || rm -rf -- \"$dir\"; }; trap cleanup EXIT; trap 'exit 130' HUP INT TERM; dir=$(mktemp -d /tmp/ibudo-paste-" + id + "-XXXXXXXXXX); chmod 700 \"$dir\"; printf '%s\\n' \"$dir\"; dir="
		output, err := run(ctx, c.profile, directory, "sh -c "+sshPasteQuote(script), nil)
		path := strings.TrimSuffix(string(output), "\n")
		if err != nil || !validSSHPastePath(path, id) || string(output) != path+"\n" {
			remove()
			return nil, "transfer_failed"
		}
		// Uploads have no total-duration limit. Retain cleanup authority until
		// explicit completion or connection teardown, including viewer loss.
		_, current, _, code := h.transferSession(ref)
		s.mu.Lock()
		retained := c.pastes[id] == entry
		entry.directory = path
		s.mu.Unlock()
		if code != "" || current != helper || !retained {
			cleanupCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			_, _ = run(cleanupCtx, c.profile, directory, "rm -rf -- "+sshPasteQuote(path), nil)
			cancel()
			remove()
			return nil, "helper_unavailable"
		}
		return sshPasteResult{ID: id, Directory: path}, ""
	case "ssh.paste.cleanup", "ssh.paste.release":
		if !hostapi.ValidUUID(request.ID) {
			return nil, "invalid_request"
		}
		s.mu.Lock()
		entry := c.pastes[request.ID]
		directory := c.directory
		s.mu.Unlock()
		if entry == nil {
			return nil, "missing_paste"
		}
		entry.mu.Lock()
		defer entry.mu.Unlock()
		if entry.sessionID != request.SessionID {
			return nil, "stale_generation"
		}
		if entry.completed != "" {
			if entry.completed != method {
				return nil, "missing_paste"
			}
			return sshPasteResult{ID: request.ID}, ""
		}
		path := entry.directory
		if method == "ssh.paste.cleanup" && path != "" {
			if !validSSHPastePath(path, request.ID) {
				return nil, "invalid_request"
			}
			if _, err := run(ctx, c.profile, directory, "rm -rf -- "+sshPasteQuote(path), nil); err != nil {
				return nil, "transfer_failed"
			}
		}
		s.mu.Lock()
		entry.directory = ""
		entry.completed = method
		entry.finished = time.Now()
		// Keep a bounded set of acknowledgements. Eviction cannot discard an
		// active directory or turn unknown cleanup into reported success.
		completed, oldest := 0, ""
		for id, paste := range c.pastes {
			if paste.completed != "" {
				completed++
				if oldest == "" || paste.finished.Before(c.pastes[oldest].finished) {
					oldest = id
				}
			}
		}
		if completed > 8 {
			delete(c.pastes, oldest)
		}
		s.mu.Unlock()
		return sshPasteResult{ID: request.ID}, ""
	default:
		return nil, "unsupported_method"
	}
}

// sshPasteSweep removes this user's paste folders under root that hold nothing changed in a day.
// A folder that find cannot inspect stays.
func sshPasteSweep(root string) string {
	hex4 := strings.Repeat("[0-9A-F]", 4)
	uuid := strings.Join([]string{hex4 + hex4, hex4, hex4, hex4, hex4 + hex4 + hex4}, "-")
	return "for old in " + sshPasteQuote(root) + "/ibudo-paste-" + uuid + "-" + strings.Repeat("[A-Za-z0-9]", 10) +
		`; do if [ -d "$old" ] && [ ! -L "$old" ] && [ -O "$old" ] && recent=$(find "$old" -mmin -1440) && [ -z "$recent" ]; then rm -rf -- "$old" || :; fi; done`
}

func sshPasteQuote(value string) string { return "'" + strings.ReplaceAll(value, "'", "'\"'\"'") + "'" }
func validSSHPastePath(path, id string) bool {
	if !hostapi.ValidUUID(id) || len(path) > 256 {
		return false
	}
	matched, _ := regexp.MatchString("^/tmp/ibudo-paste-"+regexp.QuoteMeta(id)+"-[A-Za-z0-9]{10}$", path)
	return matched
}
