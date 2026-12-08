package server

import (
	"context"
	"slices"
	"strings"
	"testing"
	"time"

	"ibudo-remote/terminalnotification"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
)

func TestTerminalNotificationParserSplitAndBounded(t *testing.T) {
	t.Parallel()
	var parser terminalnotification.Parser
	var events [][2]string
	emit := func(title, body string) { events = append(events, [2]string{title, body}) }
	for _, chunk := range []string{
		"\x1b", "]77", "7;notify;Split;part;two\x1b", "\\",
		"\x1bPtmux;\x1b\x1b]9;wrapped\x1b\x1b\\\x1b\x1b]9;also wrapped\a\x1b", "\\",
		"\x1b]9;" + strings.Repeat("x", 4096), "\a\x1b]9;after\a",
	} {
		parser.Consume([]byte(chunk), emit)
	}
	if len(events) != 2 || events[0] != [2]string{"Split", "part;two"} || events[1] != [2]string{"", "after"} {
		t.Fatalf("notifications: %+v", events)
	}
}

func TestTerminalNotificationActivityWithoutViewer(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	s.id = "notification-epoch"
	h, err := newHostServices(s.dir, s.id)
	if err != nil {
		t.Fatal(err)
	}
	s.host = h
	after, changed, _ := h.changeWaitState(0, []hostapi.Domain{hostapi.DomainActivity})
	id := "terminal-without-viewer"
	_, err = s.get(request{Backend: "ghostty", TerminalID: id, Command: &launchCommand{
		Kind:      "direct",
		Arguments: []string{"/bin/sh", "-c", `printf '\033]9;Build finished\007\033]9;Build finished\007\033]777;notify;Deploy;token=private\033\\\033]9;4;1;50\007\033]133;D;0\007\033Ptmux;\033\033]9;wrapped\007\033\\'`},
	}}, 80, 24)
	if err != nil {
		t.Fatal(err)
	}
	select {
	case <-changed:
		if _, _, relevant := h.changeWaitState(after, []hostapi.Domain{hostapi.DomainActivity}); !relevant {
			t.Fatal("notification did not invalidate Activity")
		}
	case <-time.After(3 * time.Second):
		t.Fatal("no Activity invalidation for an unattached terminal")
	}
	for deadline := time.Now().Add(3 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		rows := ownerActivityRows(t, h)
		if slices.ContainsFunc(rows, func(row activity.Record) bool { return row.EventType == "terminal.exited" }) {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("terminal exit not recorded: %+v", rows)
		}
	}
	page := activityRead(t, h.activity, "activity.history", `{"limit":10,"filter":{"eventType":"terminal.notification"}}`).(activity.Page)
	if len(page.Events) != 3 {
		t.Fatalf("notifications: %+v", page.Events)
	}
	builds, deploys := 0, 0
	ids := map[string]bool{}
	for _, row := range page.Events {
		if ids[row.ID] || row.Category != "terminal" || row.Severity != "info" || row.Status != "succeeded" ||
			row.Metadata["producer_kind"] != "server" || row.Context.PaneID == nil || *row.Context.PaneID != id ||
			row.Context.ScopeID == nil || *row.Context.ScopeID != id || row.Context.ScopeType == nil || *row.Context.ScopeType != "pane" ||
			row.Context.PaneKind == nil || *row.Context.PaneKind != "terminal" || row.Message == nil {
			t.Fatalf("unexpected notification row: %+v", row)
		}
		ids[row.ID] = true
		switch {
		case row.Summary == "Terminal notification" && *row.Message == "Build finished":
			builds++
		case row.Summary == "Deploy" && *row.Message == "[redacted]":
			deploys++
		default:
			t.Fatalf("unexpected notification text: %q %q", row.Summary, *row.Message)
		}
	}
	if builds != 2 || deploys != 1 {
		t.Fatalf("build notifications = %d, deploy notifications = %d", builds, deploys)
	}
}

func TestTerminalNotificationAcknowledgement(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	h, err := newHostServices(s.dir, "notification-epoch")
	if err != nil {
		t.Fatal(err)
	}
	s.host = h
	now := time.Now()
	record := func(pane, id string) {
		t.Helper()
		event := activity.OwnerEvent(id, "", "terminal", activity.TerminalNotificationEvent, "succeeded", nil)
		event.Context.PaneID = &pane
		event.OccurredAt = now
		if err := h.activity.Write(context.Background(), event); err != nil {
			t.Fatal(err)
		}
	}
	record("notification-pane", "first")
	record("notification-pane", "observed")
	record("other-pane", "unrelated")

	history := func() map[string]string {
		t.Helper()
		page := activityRead(t, h.activity, "activity.history", `{"limit":10,"filter":{"eventType":"terminal.notification"}}`).(activity.Page)
		states := make(map[string]string)
		for _, row := range page.Events {
			states[row.ID] = row.AttentionState
		}
		return states
	}
	if got := history(); got["first"] != "unread" || got["observed"] != "unread" || got["unrelated"] != "unread" {
		t.Fatalf("late observer history: %v", got)
	}

	// Sorts before the observed ID in a tied timestamp, but was inserted later.
	record("notification-pane", "a-newer")
	after, changed, _ := h.changeWaitState(0, []hostapi.Domain{hostapi.DomainActivity})
	request := hostapi.Request{Version: hostapi.Version, ID: "ack", Identity: &h.identity,
		Method:  "activity.acknowledge_terminal_notifications",
		Payload: []byte(`{"paneID":"notification-pane","throughID":"observed"}`)}
	if reply := h.execute(context.Background(), request); reply.Error != nil {
		t.Fatalf("viewer acknowledgement: %+v", reply.Error)
	}
	select {
	case <-changed:
		if _, _, relevant := h.changeWaitState(after, []hostapi.Domain{hostapi.DomainActivity}); !relevant {
			t.Fatal("acknowledgement did not invalidate activity")
		}
	default:
		t.Fatal("acknowledgement did not wake activity observers")
	}
	if reply := h.execute(context.Background(), request); reply.Error != nil {
		t.Fatalf("repeated acknowledgement: %+v", reply.Error)
	}
	if got := history(); got["first"] != "cleared" || got["observed"] != "cleared" ||
		got["a-newer"] != "unread" || got["unrelated"] != "unread" {
		t.Fatalf("shared history after acknowledgement: %v", got)
	}
}
