package server

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

func TestSessionTerminalMetadataIsSharedOutsideLayoutRevision(t *testing.T) {
	t.Parallel()
	s := sessionCleanupFixture(t)
	before := sessionRead(t, s.host)
	s.mu.Lock()
	s.terminalMetadata = map[string]terminalMetadata{"kept": {Title: "before the restart"}}
	s.mu.Unlock()
	viewer, peer := connectTest(t, s), connectTest(t, s)
	attach := request{Op: "attach", Backend: "ghostty", TerminalID: "kept", CWD: "/tmp", Command: &launchCommand{
		Kind: "direct", Arguments: []string{"/bin/sh", "-c", `
printf '\033]7;file://localhost/tmp\007'
while read -r command; do
  case $command in
    editor) printf '\033]2;editor\007' ;;
    noise) printf '\033]7;file://wrong-owner.invalid/var\007\033]2;\007\033c\033]7;file://localhost/\007' ;;
    folder) printf '\033]2;/tmp\007' ;;
  esac
done
`},
	}}
	viewer.send(t, attach)
	peer.send(t, attach)
	first, second := viewer.kind(t, "snapshot"), peer.kind(t, "snapshot")
	if first.PID != second.PID {
		t.Fatalf("viewers attached to different shells: %d and %d", first.PID, second.PID)
	}
	readMetadata := func() (string, map[string]map[string]string) {
		t.Helper()
		var output bytes.Buffer
		if _, code := s.host.writeSessionOperation(context.Background(), "read", strings.NewReader("{}"), &output, ""); code != "" {
			t.Fatal(code)
		}
		var data struct {
			SessionRevision  string                       `json:"sessionRevision"`
			TerminalMetadata map[string]map[string]string `json:"terminalMetadata"`
		}
		if err := json.Unmarshal(output.Bytes(), &data); err != nil {
			t.Fatal(err)
		}
		return data.SessionRevision, data.TerminalMetadata
	}
	waitMetadata := func(cwd, title string) {
		t.Helper()
		deadline := time.Now().Add(5 * time.Second)
		for {
			revision, metadata := readMetadata()
			if revision != before.SessionRevision {
				t.Fatal("metadata changed layout revision")
			}
			if metadata["kept"]["cwd"] == cwd && metadata["kept"]["title"] == title {
				return
			}
			if time.Now().After(deadline) {
				t.Fatalf("want directory %q and title %q, got %v", cwd, title, metadata)
			}
			time.Sleep(time.Millisecond * 5)
		}
	}
	// A title from before a server restart stays until this shell sets or ends one.
	waitMetadata("/tmp", "before the restart")
	viewer.send(t, request{Op: "input", Data: []byte("editor\n")})
	waitMetadata("/tmp", "editor")
	if _, code := runCommand(s.host, "rename-kept", "pane.rename", renameArguments("kept", "user title")); code != "" {
		t.Fatal(code)
	}
	before = sessionRead(t, s.host)
	// Another host's directory, an empty title and a terminal reset (tsc -w clears the screen with
	// one) change nothing; only the directory that follows them does.
	viewer.send(t, request{Op: "input", Data: []byte("noise\n")})
	waitMetadata("/", "editor")
	// The folder is what an untitled tab shows, so a shell that reports it as a title has none.
	viewer.send(t, request{Op: "input", Data: []byte("folder\n")})
	waitMetadata("/", "")
}

func TestZshTitleEndsWithTheProgramThatSetIt(t *testing.T) {
	t.Parallel()
	integration, err := filepath.Abs("../../../Ibudo/shell-integration/zsh/ghostty-integration")
	if err != nil {
		t.Fatal(err)
	}
	for _, test := range []struct{ name, hooks, want string }{
		{"plain shell", "", ""},
		{"shell with its own titles", `
precmd() { printf '\e]2;ready\a' }
preexec() { printf '\e]2;%s\a' "$1" }
`, "ready"},
	} {
		t.Run(test.name, func(t *testing.T) {
			t.Parallel()
			dir := t.TempDir()
			rc := test.hooks + "PS1='ready> '\nsource '" + integration + "'\n"
			if err := os.WriteFile(filepath.Join(dir, ".zshrc"), []byte(rc), 0o600); err != nil {
				t.Fatal(err)
			}
			s := sessionCleanupFixture(t)
			viewer := connectTest(t, s)
			viewer.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "kept", CWD: "/tmp",
				Command:     &launchCommand{Kind: "direct", Arguments: []string{"/bin/zsh", "-di"}},
				Environment: map[string]string{"HOME": dir, "ZDOTDIR": dir, "PATH": "/usr/bin:/bin", "TERM": "xterm-256color"}})
			viewer.output(t, "\x1b[?2004h")
			waitTitle := func(want string) {
				t.Helper()
				deadline := time.Now().Add(5 * time.Second)
				for {
					s.mu.Lock()
					metadata, ok := s.terminalMetadata["kept"]
					s.mu.Unlock()
					if ok && metadata.Title == want {
						return
					}
					if time.Now().After(deadline) {
						t.Fatalf("title = %q, want %q", metadata.Title, want)
					}
					time.Sleep(time.Millisecond * 5)
				}
			}
			waitTitle(test.want)
			for range 2 {
				viewer.send(t, request{Op: "input", Data: []byte("printf '\\e]2;program\\a'; read -r\r")})
				waitTitle("program")
				viewer.send(t, request{Op: "input", Data: []byte("\r")})
				waitTitle(test.want)
			}
		})
	}
}

func TestSessionSSHTitleSurvivesReconnectUntilPaneRemoval(t *testing.T) {
	t.Parallel()
	s := sessionCleanupFixture(t)
	h := s.host
	created, code := h.executeSSHProfiles(context.Background(), "ssh.profiles.create",
		json.RawMessage(`{"draft":{"displayName":"test","address":"example.invalid","proxyCommand":"exec /bin/sleep 60"}}`))
	if code != "" {
		t.Fatal(code)
	}
	profile := created.(sshprofile.MutationResult).Profile
	snapshot := testSSHConnectionSnapshot()
	snapshot.PaneID = "ssh-pane"
	snapshot.Resource.Owner = h.identity
	snapshot.Resource.ProfileID = profile.ID
	snapshot.Resource.ProfileRevision = profile.Revision
	resource := snapshot.Resource
	ref := managedTerminalReference{resource.ConnectionID, resource.Generation}
	s.sshConnections = map[string]*sshConnection{ref.ConnectionID: {snapshot: snapshot, profile: *profile}}
	s.managedLedger = map[string]*sshConnectionSnapshot{resource.TerminalID: snapshot}
	seeded, err := setSSHConnection(`{"sshTerminalContext":{"launchIdentity":{"profileID":"`+profile.ID+`"}}}`, resource, sshRowConnection{State: sshFailed})
	if err != nil {
		t.Fatal(err)
	}
	sessionSQL(t, h, "UPDATE session_pane_tabs SET payload = ? WHERE id = ?", seeded, snapshot.PaneID)
	before := sessionRead(t, h)
	cursor := h.currentRevision()

	cmd := exec.Command("/bin/sh", "-c", `
printf '\033]133;C\007\033]2;finished editor\007'; read -r next
printf '\033]133;D\007'; read -r next
printf '\033]133;C\007\033]7;file://localhost/tmp\007\033]2;remote editor\007'; exit 1`)
	s.mu.Lock()
	old, err := s.startTerminalLocked(request{TerminalID: resource.TerminalID}, 80, 24, cmd, &ref, nil)
	s.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	for _, title := range []string{"finished editor", ""} {
		deadline := time.Now().Add(5 * time.Second)
		for {
			got, ok := sessionRead(t, h).TerminalMetadata[snapshot.PaneID]
			if ok && got == (terminalMetadata{Title: title}) {
				break
			}
			if time.Now().After(deadline) {
				t.Fatalf("SSH title = %v, want %q", got, title)
			}
			time.Sleep(time.Millisecond * 5)
		}
		if _, err := old.master.Write([]byte("\n")); err != nil {
			t.Fatal(err)
		}
	}
	waitSSHState(t, h, ref, sshFailed)
	read := sessionRead(t, h)
	want := terminalMetadata{Title: "remote editor"}
	if got := read.TerminalMetadata; len(got) != 1 || got[snapshot.PaneID] != want {
		t.Errorf("expected title only, keyed by SSH pane ID, got %v", got)
	}
	if read.SessionRevision != before.SessionRevision {
		t.Error("SSH title changed the layout revision")
	}
	if _, _, relevant := h.changeWaitState(cursor, []hostapi.Domain{hostapi.DomainSession}); !relevant {
		t.Error("SSH title did not wake session waiters")
	}

	if _, code := runCommand(h, "reconnect", "ssh.reconnect", sshReconnectArgumentsJSON(snapshot.PaneID, &resource.Generation)); code != "" {
		t.Fatal(code)
	}
	reconnected := *sshPaneResource(paneRowByID(t, h, snapshot.PaneID).Payload)
	if reconnected.TerminalID == resource.TerminalID {
		t.Fatal("reconnect did not replace the terminal ID")
	}
	s.recordTerminalMetadata(old, terminalMetadata{Title: "stale title"}, true)
	if got := sessionRead(t, h).TerminalMetadata[snapshot.PaneID]; got != want {
		t.Errorf("reconnect lost the SSH title: %v", got)
	}

	if _, code := runCommand(h, "close-ssh", "pane.close", closePaneArguments(snapshot.PaneID, true)); code != "" {
		t.Fatal(code)
	}
	if _, ok := sessionRead(t, h).TerminalMetadata[snapshot.PaneID]; ok {
		t.Error("removed SSH pane still publishes a title")
	}
	s.mu.Lock()
	_, retained := s.terminalMetadata[reconnected.TerminalID]
	s.mu.Unlock()
	if retained {
		t.Error("removed SSH title was retained in terminal metadata")
	}
}

func TestSessionSSHTitleRestoresAndPrunesFromLedger(t *testing.T) {
	t.Parallel()
	s := sessionCleanupFixture(t)
	owner := hostapi.Identity{ServerID: s.host.identity.ServerID, Epoch: "retired"}

	kept := testSSHConnectionSnapshot()
	kept.PaneID = "ssh-pane"
	kept.Resource.Owner = owner

	closed := *kept
	closed.PaneID = "ssh-closed"
	closed.Resource.ConnectionID = "aaaaaaaa-2222-3333-4444-555555555555"
	closed.Resource.TerminalID = "ssh-closed-term"
	closed.Closed = true

	orphan := *kept
	orphan.PaneID = "ssh-removed"
	orphan.Resource.ConnectionID = "bbbbbbbb-2222-3333-4444-555555555555"
	orphan.Resource.TerminalID = "ssh-orphan-term"

	s.ledger = map[string]*int{
		kept.Resource.TerminalID:   nil,
		closed.Resource.TerminalID: nil,
		orphan.Resource.TerminalID: nil,
	}
	s.managedLedger = map[string]*sshConnectionSnapshot{
		kept.Resource.TerminalID:   kept,
		closed.Resource.TerminalID: &closed,
		orphan.Resource.TerminalID: &orphan,
	}
	s.terminalMetadata = map[string]terminalMetadata{
		kept.Resource.TerminalID:   {Title: "remote editor"},
		closed.Resource.TerminalID: {Title: "closed title"},
		orphan.Resource.TerminalID: {Title: "orphan title"},
	}
	if err := s.saveLedger(); err != nil {
		t.Fatal(err)
	}
	if err := s.loadLedger(); err != nil {
		t.Fatal(err)
	}

	want := terminalMetadata{Title: "remote editor"}
	if got := sessionRead(t, s.host).TerminalMetadata; len(got) != 1 || got[kept.PaneID] != want {
		t.Fatalf("expected restored title for kept SSH pane only, got %v", got)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if got := s.terminalMetadata; len(got) != 1 || got[kept.Resource.TerminalID] != want {
		t.Fatalf("expected only kept terminal metadata after reload/prune, got %v", got)
	}
}
