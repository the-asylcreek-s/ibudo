package main

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/json"

	"ibudo-terminal-server/internal/hostapi"
)

const terminalNotificationEvent = "terminal.notification"

func (s *server) recordPTYNotification(t *terminal, title, body string) {
	remote := t.remoteTmuxNotifications.Load()
	if !t.tmuxNotificationCovered.Load() && (remote == nil || !remote.tmuxCovered.Load()) {
		s.recordTerminalNotification(t, title, body, nil)
	}
}

func (s *server) recordTerminalNotification(t *terminal, title, body string, metadata map[string]any) {
	s.recordTerminalNotificationWithID(t, "notification/"+rand.Text(), title, body, metadata)
}

func (s *server) recordTerminalNotificationWithID(t *terminal, id, title, body string, metadata map[string]any) {
	event := ownerEvent(id, "", "terminal", terminalNotificationEvent, "succeeded", metadata)
	event.Summary, event.Message = title, body
	event.Context = t.activityContext
	event.Context.PaneKind = activityText("terminal")
	event.Context.PaneID = activityText(t.id)
	event.Context.ScopeType = activityText("pane")
	event.Context.ScopeID = activityText(t.id)
	s.host.recordOwnerEvent(event)
}

// Use insertion order so two notifications recorded in the same millisecond
// cannot cause an acknowledgement to clear a later, unseen event.
func (a *hostActivity) acknowledgeTerminalNotifications(ctx context.Context, payload json.RawMessage) (bool, string) {
	var req struct {
		PaneID    string `json:"paneID"`
		ThroughID string `json:"throughID"`
	}
	if hostapi.Decode(payload, &req) != nil || req.PaneID == "" || len(req.PaneID) > 8192 ||
		req.ThroughID == "" || len(req.ThroughID) > 256 {
		return false, "invalid_request"
	}
	const ownerNotification = `event_type=? AND pane_id=? AND
		CASE WHEN json_valid(metadata) THEN json_extract(metadata,'$.producer_kind') END='server' AND
		CASE WHEN json_valid(metadata) THEN json_extract(metadata,'$.owning_server') END=?`
	changed := false
	err := a.storage.WithDatabase(ctx, func(db *sql.DB) error {
		result, err := db.ExecContext(ctx, `UPDATE activity_events SET attention_state='cleared'
			WHERE attention_state='unread' AND `+ownerNotification+
			` AND rowid <= (SELECT rowid FROM activity_events WHERE id=? AND `+ownerNotification+`)`,
			terminalNotificationEvent, req.PaneID, a.identity.ServerID,
			req.ThroughID, terminalNotificationEvent, req.PaneID, a.identity.ServerID)
		if err != nil {
			return err
		}
		count, err := result.RowsAffected()
		changed = count != 0
		return err
	})
	return changed, activityErrorCode(err)
}
