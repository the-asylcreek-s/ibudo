package main

import "crypto/rand"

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
