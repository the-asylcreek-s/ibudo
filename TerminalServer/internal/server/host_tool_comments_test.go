package server

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"ibudo-remote/hosttools"

	"ibudo-terminal-server/internal/sshprofile"
)

func seedCommentTabs(t *testing.T, h *hostServices) {
	t.Helper()
	sessionSQL(t, h, `
INSERT INTO session_windows (id,selected_workspace_id,payload,updated_at) VALUES ('window','work','{}','now');
INSERT INTO session_workspaces VALUES ('work','window',0,'{}','now');
INSERT INTO session_workspace_tabs VALUES ('tab','window','work',0,'{}','now'), ('other','window','work',1,'{}','now');`)
}

func listToolComments(t *testing.T, s *server, tab string) []composerComment {
	t.Helper()
	list := composerRPC(t, s, "composer.list", fmt.Sprintf(`{"workspaceTabID":%q}`, tab))
	var value struct{ Comments []composerComment }
	if list.Error != nil || json.Unmarshal(list.Result, &value) != nil {
		t.Fatalf("list: %+v %s", list.Error, list.Result)
	}
	return value.Comments
}

func TestHostToolCommentsUseLiveTerminalAndCommittedTab(t *testing.T) {
	t.Parallel()
	s, home := hostToolFixture(t)
	seedCommentTabs(t, s.host)
	const id = "comment-editor"
	path := filepath.Join(home, "unsaved.txt")
	launch := sessionCleanupRequest(id)
	launch.HostDefaults = true
	launch.CWD = home
	launch.Command = nil
	terminal, err := s.get(launch, 80, 24)
	if err != nil || terminal.tools == nil {
		t.Fatalf("start owner tools: %v", err)
	}
	report := func(request hosttools.Request) (string, error) {
		t.Helper()
		input, err := json.Marshal(request)
		if err != nil {
			t.Fatal(err)
		}
		helper := exec.Command(filepath.Join(home, ".ibudo", "tool-helper"), "internal-tool-report")
		helper.Env = append(append(os.Environ(), "HOME="+home), terminal.tools.Environment()...)
		helper.Stdin = bytes.NewReader(input)
		output, err := helper.CombinedOutput()
		return string(output), err
	}

	register := hosttools.Request{Method: "tool.register", CurrentFile: &path, CWD: &home,
		ProcessID: terminal.pid, RPCPath: filepath.Join(home, "nvim.sock")}
	register.Address.ToolKind, register.Address.ToolInstanceID, register.Address.ToolGeneration = "nvim", "editor", 1
	raw, err := report(register)
	var registered hosttools.Registration
	if err != nil || json.Unmarshal([]byte(raw), &registered) != nil {
		t.Fatalf("register: %v: %s", err, raw)
	}
	request := toolAction("tool.nvim.comment", registered)
	request.Comment = &hosttools.Comment{
		CommentID: "original", Path: path, StartLine: 1, EndLine: 2,
		SelectedText: "unsaved\nsource", CommentText: "Review this.",
	}
	submit := func(want string) {
		t.Helper()
		request.Sequence++
		output, err := report(request)
		if (want == "ok") != (err == nil) || !strings.Contains(output, want) {
			t.Fatalf("sequence %d: want %s, got %v: %s", request.Sequence, want, err, output)
		}
	}
	submit("stale_tool_context")
	sessionSQL(t, s.host, "INSERT INTO session_pane_tabs VALUES (?, 'tab',0,'terminal','{}','now')", id)
	submit("ok")
	submit("ok")
	if got := listToolComments(t, s, "tab"); len(got) != 1 || got[0].ID != "original" ||
		got[0].Location.Kind != "ownerFile" || got[0].Location.Path != path || got[0].Location.RootPath != home ||
		got[0].SelectedText != request.Comment.SelectedText {
		t.Fatalf("comment: %+v", got)
	}
	if code := s.appendHostToolComment("unknown", terminal.tools, home, request); code != "stale_tool_identity" {
		t.Fatal(code)
	}
	if code := s.appendHostToolComment(id, &hosttools.Session{}, home, request); code != "stale_tool_identity" {
		t.Fatal(code)
	}
	sessionSQL(t, s.host, "UPDATE session_pane_tabs SET workspace_tab_id = 'other' WHERE id = ?", id)
	request.Comment.CommentID = "moved"
	submit("ok")
	if got := listToolComments(t, s, "other"); len(got) != 1 || got[0].ID != "moved" {
		t.Fatalf("moved comment: %+v", got)
	}
	sessionSQL(t, s.host, "DELETE FROM session_pane_tabs WHERE id = ?", id)
	submit("stale_tool_context")
}

// TestBundledPluginReachesTheHostHandlers types the plugin's commands into a real Neovim that
// Ibudo discovered, and reads what the host's comment and open handlers received.
func TestBundledPluginReachesTheHostHandlers(t *testing.T) {
	t.Parallel()
	nvim, err := exec.LookPath("nvim")
	if err != nil {
		t.Skip("nvim is required")
	}
	s, home := hostToolFixture(t)
	seedCommentTabs(t, s.host)
	const id = "plugin-editor"
	sessionSQL(t, s.host, "INSERT INTO session_pane_tabs VALUES (?, 'tab',0,'terminal','{}','now')", id)
	opened := make(chan struct{}, 4)
	s.toolOpenChecked = func() { opened <- struct{}{} }
	file, other := filepath.Join(home, "loaded.txt"), filepath.Join(home, "unloaded.txt")
	for _, path := range []string{file, other} {
		if err := os.WriteFile(path, []byte("one\ntwo\nthree\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	plugin := filepath.Join(s.resourcesRoot, "tool-integrations", "ibudo.nvim")
	command := strings.Join([]string{sshprofile.ShellQuote(nvim), "-u", "NONE", "-i", "NONE",
		"--cmd", sshprofile.ShellQuote("set rtp^=" + plugin), "--cmd", "'runtime plugin/ibudo.lua'", "--", sshprofile.ShellQuote(file)}, " ")
	c := connectTest(t, s)
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, CWD: home, HostDefaults: true})
	c.kind(t, "snapshot")
	drainToolTerminal(t, c)
	c.send(t, request{Op: "input", Data: []byte("exec " + command + "\r")})
	toolRegistration(t, s, id, "nvim") // discovery has attached and set ibudo_channel

	c.send(t, request{Op: "input", Data: []byte("\x1b:2,3IbudoComment\rplugin note\r")})
	var comments []composerComment
	for deadline := time.Now().Add(10 * time.Second); len(comments) == 0 && time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
		comments = listToolComments(t, s, "tab")
	}
	if len(comments) != 1 || comments[0].Location.Path != file || comments[0].LineRange.StartLine != 2 ||
		comments[0].LineRange.EndLine != 3 || comments[0].SelectedText != "two\nthree" || comments[0].CommentText != "plugin note" {
		t.Fatalf("comment: %+v", comments)
	}

	c.send(t, request{Op: "input", Data: []byte("\x1b:IbudoOpenCurrent\r")})
	select {
	case <-opened:
	case <-time.After(10 * time.Second):
		t.Fatal("the open command did not reach the host's open handler")
	}

	// A file the editor has not loaded never reaches the host: the plugin edits it itself.
	state := filepath.Join(home, "editor-state")
	c.send(t, request{Op: "input", Data: []byte("\x1b:IbudoOpenPath " + other + "\r")})
	c.send(t, request{Op: "input", Data: []byte("\x1b:lua vim.fn.writefile({vim.api.nvim_buf_get_name(0)}, " + strconv.Quote(state) + ")\r")})
	for deadline := time.Now().Add(10 * time.Second); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
		if data, _ := os.ReadFile(state); string(data) == other+"\n" {
			if len(opened) != 0 {
				t.Fatal("the unloaded file reached the host's open handler")
			}
			return
		}
	}
	got, _ := os.ReadFile(state)
	t.Fatalf("the unloaded file was not edited: current buffer %q", got)
}
