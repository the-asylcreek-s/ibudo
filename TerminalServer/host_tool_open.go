package main

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"path"
	"sync"
	"time"

	"ibudo-remote/hosttools"
	"ibudo-remote/sshclient"
)

const toolOpenTimeout = 4 * time.Second

type toolOpenRequest struct {
	ID        string                 `json:"id"`
	TabID     string                 `json:"workspaceTabID"`
	PaneID    string                 `json:"paneContentID"`
	Path      string                 `json:"path"`
	Root      string                 `json:"rootPath"`
	SSH       *sshConnectionResource `json:"sshResource,omitempty"`
	SessionID string                 `json:"sshSessionID,omitempty"`
}

type pendingToolOpen struct {
	request           toolOpenRequest
	reply             chan string
	claim             string
	expires           time.Time
	withCurrentSource func(award func()) string
}

type toolOpenQueue struct {
	mu      sync.Mutex
	pending []*pendingToolOpen
	changed chan struct{}
}

func (q *toolOpenQueue) enqueue(request toolOpenRequest, withCurrentSource func(award func()) string) *pendingToolOpen {
	q.mu.Lock()
	defer q.mu.Unlock()
	if len(q.pending) >= 64 {
		return nil
	}
	request.ID = rand.Text()
	entry := &pendingToolOpen{request: request, reply: make(chan string, 1), expires: time.Now().Add(toolOpenTimeout), withCurrentSource: withCurrentSource}
	q.pending = append(q.pending, entry)
	if q.changed != nil {
		close(q.changed)
		q.changed = nil
	}
	return entry
}

func (q *toolOpenQueue) await(entry *pendingToolOpen) string {
	if entry == nil {
		return "tool_open_busy"
	}
	timer := time.NewTimer(time.Until(entry.expires))
	defer timer.Stop()
	select {
	case result := <-entry.reply:
		return result
	case <-timer.C:
		q.mu.Lock()
		defer q.mu.Unlock()
		for i, pending := range q.pending {
			if pending == entry {
				q.remove(i)
				if entry.claim == "" {
					return "no Ibudo app is showing this tab"
				}
				return "Ibudo did not confirm the preview"
			}
		}
		// A reply removed the entry while the timer fired.
		return <-entry.reply
	}
}

func (q *toolOpenQueue) remove(index int) {
	copy(q.pending[index:], q.pending[index+1:])
	q.pending[len(q.pending)-1] = nil
	q.pending = q.pending[:len(q.pending)-1]
}

type toolOpenClaim struct {
	Request         *toolOpenRequest `json:"request,omitempty"`
	Token           string           `json:"claimToken,omitempty"`
	// Relative, so viewers on another Mac never compare against the owner's wall clock.
	ExpiresInMS int64 `json:"expiresInMs,omitempty"`
}

func (q *toolOpenQueue) claim(ctx context.Context, tabs []string) toolOpenClaim {
	shown := make(map[string]bool, len(tabs))
	for _, tab := range tabs {
		shown[tab] = true
	}
search:
	for {
		q.mu.Lock()
		if ctx.Err() != nil {
			q.mu.Unlock()
			return toolOpenClaim{}
		}
		for _, entry := range q.pending {
			if entry.claim == "" && shown[entry.request.TabID] && time.Now().Before(entry.expires) {
				q.mu.Unlock()
				if result := q.claimEntry(ctx, entry); result.Request != nil {
					return result
				}
				continue search
			}
		}
		if q.changed == nil {
			q.changed = make(chan struct{})
		}
		changed := q.changed
		q.mu.Unlock()
		select {
		case <-ctx.Done():
			return toolOpenClaim{}
		case <-changed:
		}
	}
}

func (q *toolOpenQueue) claimEntry(ctx context.Context, entry *pendingToolOpen) toolOpenClaim {
	var result toolOpenClaim
	finish := func(failure string) {
		q.mu.Lock()
		defer q.mu.Unlock()
		for i, pending := range q.pending {
			if pending != entry || pending.claim != "" || ctx.Err() != nil || !time.Now().Before(pending.expires) {
				continue
			}
			if failure != "" {
				entry.reply <- failure
				q.remove(i)
				return
			}
			entry.claim = rand.Text()
			result = toolOpenClaim{Request: &entry.request, Token: entry.claim, ExpiresInMS: time.Until(entry.expires).Milliseconds()}
			return
		}
	}
	// Reuse the enqueue lock order: source locks first, then the queue lock.
	if entry.withCurrentSource == nil {
		finish("")
	} else if code := entry.withCurrentSource(func() { finish("") }); code != "" {
		finish(code)
	}
	return result
}

func (q *toolOpenQueue) reply(id, token, failure string) bool {
	q.mu.Lock()
	defer q.mu.Unlock()
	for i, entry := range q.pending {
		if entry.request.ID == id && entry.claim == token && token != "" && time.Now().Before(entry.expires) {
			entry.reply <- failure
			q.remove(i)
			return true
		}
	}
	return false
}

func (h *hostServices) executeToolOpen(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	switch method {
	case "tools.open.claim":
		var request struct {
			TabIDs []string `json:"workspaceTabIDs"`
		}
		if decodeSSHRequest(payload, &request) != nil || len(request.TabIDs) == 0 || len(request.TabIDs) > 128 {
			return nil, "invalid_request"
		}
		ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
		defer cancel()
		return h.toolOpens.claim(ctx, request.TabIDs), ""
	case "tools.open.reply":
		var request struct {
			ID      string `json:"id"`
			Token   string `json:"claimToken"`
			Failure string `json:"failure,omitempty"`
		}
		if decodeSSHRequest(payload, &request) != nil || request.ID == "" || request.Token == "" || len(request.Failure) > 128 {
			return nil, "invalid_request"
		}
		if !h.toolOpens.reply(request.ID, request.Token, request.Failure) {
			return nil, "stale_tool_open_claim"
		}
		return struct{}{}, ""
	}
	return nil, "unsupported_method"
}

func toolOpenFile(pane committedToolPane, file string, cwd *string) toolOpenRequest {
	root := path.Dir(file)
	if cwd != nil && *cwd != file && commentPathWithinRoot(file, *cwd) {
		root = *cwd
	}
	return toolOpenRequest{TabID: pane.tabID, PaneID: pane.id, Path: file, Root: root}
}

func (s *server) openHostToolFile(id string, session *hosttools.Session, request hosttools.Request) string {
	var entry *pendingToolOpen
	code := s.withHostToolPane(id, session, func(pane committedToolPane) string {
		open := toolOpenFile(pane, request.AbsoluteRemotePath, request.CWD)
		entry = s.host.toolOpens.enqueue(open, func(award func()) string {
			return s.withHostToolPane(id, session, func(current committedToolPane) string {
				if current.id != open.PaneID || current.tabID != open.TabID {
					return "stale_tool_context"
				}
				award()
				return ""
			})
		})
		return ""
	})
	if code != "" {
		return code
	}
	return s.host.toolOpens.await(entry)
}

func (s *server) openSSHToolFile(connection *sshConnection, helper *sshHelperSession, request sshclient.ToolRequest) string {
	var entry *pendingToolOpen
	code := s.withSSHToolPane(connection, helper, request, func(pane committedToolPane, resource sshConnectionResource, session string) string {
		open := toolOpenFile(pane, request.AbsoluteRemotePath, request.CWD)
		open.SSH, open.SessionID = &resource, session
		entry = s.host.toolOpens.enqueue(open, nil)
		return ""
	})
	if code != "" {
		return code
	}
	return s.host.toolOpens.await(entry)
}
