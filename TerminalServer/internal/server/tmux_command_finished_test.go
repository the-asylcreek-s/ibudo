package server

import (
	"encoding/json"
	"testing"
)

// Each OSC 133;D a tmux pane prints raises the owning terminal's commandsFinished by one. A
// notification printed after both marks proves the stream is past them, so a duplicate would show.
func TestTmuxCommandFinishedCountsOncePerMark(t *testing.T) {
	t.Parallel()
	binary := tmuxBinary(t)
	s, home := hostToolFixture(t)
	socket, run := existingToolTmux(t, home, binary)
	pane := run("display-message", "-p", "-t", "old", "#{pane_id}")
	attachNotificationTmux(t, s, socket, binary, "owner", "old", run)
	count := func() uint64 {
		s.mu.Lock()
		defer s.mu.Unlock()
		return s.terminalMetadata["owner"].CommandsFinished
	}
	if count() != 0 {
		t.Fatalf("count %d before any command finished", count())
	}
	run("send-keys", "-t", pane, `printf '\033]133;A\007\033]133;D;0\007'`, "Enter")
	awaitTmuxNotification(t, "the first finished command", func() bool { return count() == 1 })
	run("send-keys", "-t", pane, `printf '\033]133;D\007\033]777;notify;Done;marker\007'`, "Enter")
	awaitTmuxNotification(t, "the marker notification", func() bool { return len(notificationTmuxRows(t, s)) == 1 })
	if got := count(); got != 2 {
		t.Fatalf("commandsFinished %d, want 2", got)
	}
	metadata, _ := s.host.paneReports()
	data, _ := json.Marshal(metadata["owner"])
	if string(data) != `{"commandsFinished":2}` {
		t.Fatalf("published metadata %s", data)
	}
	// A burst is added in batches, without losing a mark.
	run("send-keys", "-t", pane, `printf '\033]133;D\007%.0s' $(seq 50)`, "Enter")
	awaitTmuxNotification(t, "the burst of finished commands", func() bool { return count() == 52 })
}
