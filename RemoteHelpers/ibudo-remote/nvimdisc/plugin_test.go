package nvimdisc

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"ibudo-remote/internal/remotetool"
)

// TestBundledPluginCommands drives the shipped ibudo.nvim in a real Neovim against a real
// discoverer: the commands are typed, and the requests are read where the server would handle them.
func TestBundledPluginCommands(t *testing.T) {
	t.Parallel()
	plugin, err := filepath.Abs("../../../Ibudo/tool-integrations/ibudo.nvim")
	if err != nil {
		t.Fatal(err)
	}
	l := newLab(t)
	if err := os.WriteFile(l.file("multi.txt"), []byte("one\ntwo\nthree\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	e := l.startNvim(t, "--cmd", "set rtp^="+plugin, "--cmd", "runtime plugin/ibudo.lua", "multi.txt")
	messages := func() string {
		out, _ := lua(t, e, "return vim.api.nvim_exec2('messages', { output = true }).output").(string)
		return out
	}
	// The command's own error is the confirmation; it is checked by the text it must carry.
	awaitMessage := func(want string) {
		t.Helper()
		eventually(t, "message "+want, func() bool { return strings.Contains(messages(), want) })
	}

	// Before Ibudo attaches there is no channel: the comment is refused and kept for a retry.
	e.type_(t, ":1,2IbudoComment\rfirst note\r")
	awaitMessage("Ibudo is not attached to this Neovim")

	s, d := attached(t)
	forwarded := make(chan remotetool.Request, 4)
	forward := func(r remotetool.Request) (any, error) { forwarded <- r; return nil, nil }
	s.SetCommentForwarder(forward)
	s.SetOpenForwarder(forward)
	d.Foreground(identityOf(t, e.leader))
	waitRegistration(t, s, "the registration", hasBuffers(l.file("multi.txt")))
	next := func() remotetool.Request {
		t.Helper()
		select {
		case r := <-forwarded:
			return r
		case <-time.After(10 * time.Second):
			t.Fatal("nothing reached the server")
			return remotetool.Request{}
		}
	}

	e.type_(t, ":IbudoCommentRetry\r")
	r := next()
	if r.Method != remotetool.CommentMethod || r.Comment == nil || !strings.HasPrefix(r.Comment.CommentID, "nvim-comment-") ||
		r.Comment.Path != l.file("multi.txt") || r.Comment.StartLine != 1 || r.Comment.EndLine != 2 ||
		r.Comment.SelectedText != "one\ntwo" || r.Comment.CommentText != "first note" {
		t.Fatalf("retried comment %+v %+v", r, r.Comment)
	}

	e.type_(t, ":2,3IbudoComment\rsecond note\r")
	if r := next(); r.Comment == nil || r.Comment.StartLine != 2 || r.Comment.EndLine != 3 || r.Comment.CommentText != "second note" {
		t.Fatalf("direct comment %+v %+v", r, r.Comment)
	}

	// The documented operator mappings select lines like a native operator.
	e.type_(t, ":lua local m = require('ibudo'); vim.keymap.set({'n','x'}, '<leader>ic', m.comment_operator, { expr = true }); vim.keymap.set('n', '<leader>icc', m.comment_line, { expr = true })\r")
	e.type_(t, "gg\\ic2jop note\r")
	if r := next(); r.Comment == nil || r.Comment.StartLine != 1 || r.Comment.EndLine != 3 || r.Comment.CommentText != "op note" {
		t.Fatalf("operator comment %+v %+v", r, r.Comment)
	}
	e.type_(t, "2G\\icccc note\r")
	if r := next(); r.Comment == nil || r.Comment.StartLine != 2 || r.Comment.EndLine != 2 || r.Comment.CommentText != "cc note" {
		t.Fatalf("line comment %+v %+v", r, r.Comment)
	}

	e.type_(t, ":IbudoOpenCurrent\r")
	if r := next(); r.Method != remotetool.OpenInIbudoMethod || r.AbsoluteRemotePath != l.file("multi.txt") {
		t.Fatalf("open current %+v", r)
	}

	// A file the editor has not loaded is refused by the server, so the plugin edits it itself.
	e.type_(t, ":IbudoOpenPath b.txt\r")
	awaitMessage("stale_tool_context")
	eventually(t, "the fallback :edit", func() bool {
		return lua(t, e, "return vim.api.nvim_buf_get_name(0)") == l.file("b.txt")
	})
	if len(forwarded) != 0 {
		t.Fatal("the refused open was forwarded")
	}
}
