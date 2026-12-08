package server

import (
	"crypto/rand"

	"ibudo-terminal-server/internal/activity"
)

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
	event := activity.OwnerEvent(id, "", "terminal", activity.TerminalNotificationEvent, "succeeded", metadata)
	event.Summary, event.Message = title, body
	event.Context = t.activityContext
	event.Context.PaneKind = activity.Text("terminal")
	event.Context.PaneID = activity.Text(t.id)
	event.Context.ScopeType = activity.Text("pane")
	event.Context.ScopeID = activity.Text(t.id)
	s.host.recordOwnerEvent(event)
}
