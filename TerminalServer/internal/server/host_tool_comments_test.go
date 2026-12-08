package server

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"ibudo-remote/hosttools"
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
	for _, mode := range []string{"helper-only", "dual"} {
		t.Run(mode, func(t *testing.T) {
			s, home := hostToolFixture(t)
			seedCommentTabs(t, s.host)
			const id = "comment-editor"
			path := filepath.Join(home, "unsaved.txt")
			launch := sessionCleanupRequest(id)
			launch.HostDefaults = mode == "helper-only"
			launch.CWD = home
			if launch.HostDefaults {
				launch.Command = nil
			} else {
				launch.Environment = map[string]string{"HOME": home,
					"IBUDO_SOCKET_PATH": filepath.Join(home, "absent-app.sock")}
			}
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
		})
	}
}
