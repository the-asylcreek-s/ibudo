package activity

import (
	"context"
	"fmt"
	"strings"
	"testing"

	"ibudo-remote/gitrepository"
)

func TestActivityDisplayPersistsEveryOwnerFamily(t *testing.T) {
	cases := []struct{ kind, category, status, operation, want string }{
		{"terminal.created", "terminal", "succeeded", "", "Terminal opened: project"},
		{"terminal.exited", "terminal", "failed", "", "Terminal exited: project · failed"},
		{"terminal.lost", "terminal", "blocked", "", "Terminal lost after server restart: project"},
		{"terminal.failed", "terminal", "failed", "", "Open terminal: project · failed"},
		{"ssh.connection.accepted", "ssh", "started", "", "Connect SSH: Production · in progress"},
		{"ssh.connection.connected", "ssh", "succeeded", "", "SSH connected: Production"},
		{"ssh.connection.disconnected", "ssh", "succeeded", "", "SSH disconnected: Production"},
		{"ssh.connection.failed", "ssh", "failed", "", "Connect SSH: Production · failed"},
		{"ssh.connection.lost", "ssh", "blocked", "", "SSH connection lost: Production"},
		{"ssh.helper.ready", "remote_helper", "succeeded", "", "Remote helper ready: Production"},
		{"ssh.helper.ended", "remote_helper", "succeeded", "", "Remote helper ended: Production"},
		{"ssh.helper.unavailable", "remote_helper", "failed", "", "Remote helper: Production · failed"},
		{"ssh.transfer", "ssh", "succeeded", "transfer", "Upload file: archive.zip · completed"},
		{"ssh.transfer", "ssh", "succeeded", "copy", "Copy file: archive.zip · completed"},
		{"git.operation", "git", "succeeded", "fetch", "Git fetch: project · completed"},
		{"snippet.create", "system", "succeeded", "create", "Create snippet: Deploy preview · completed"},
		{"snippet.update", "system", "failed", "update", "Update snippet: Deploy preview · failed"},
		{"snippet.delete", "system", "succeeded", "delete", "Delete snippet: Deploy preview · completed"},
		{"ssh.profile.create", "ssh", "succeeded", "create", "Create SSH profile: Production · completed"},
		{"ssh.profile.update", "ssh", "failed", "update", "Update SSH profile: Production · failed"},
		{"ssh.profile.favorite", "ssh", "succeeded", "favorite", "Set SSH profile favorite: Production · completed"},
		{"ssh.profile.duplicate", "ssh", "succeeded", "duplicate", "Duplicate SSH profile: Production · completed"},
		{"ssh.profile.delete", "ssh", "succeeded", "delete", "Delete SSH profile: Production · completed"},
		{"ssh.profile.recover", "ssh", "succeeded", "recover", "Recover SSH profile: Production · completed"},
		{"ssh.profile.deleteInvalid", "ssh", "succeeded", "deleteInvalid", "Delete invalid SSH profile: Production · completed"},
		{"ssh.profile.import", "ssh", "succeeded", "import", "Import SSH profiles: Production · completed"},
		{"remote_server.reconnect_gave_up", "ssh", "failed", "", "Remote server turned off: Production · reconnects failed for 10 minutes"},
	}
	a, _ := activityFixture(t)
	for i, c := range cases {
		event := OwnerEvent(fmt.Sprintf("event-%d", i), fmt.Sprintf("op-%d", i), c.category, c.kind, c.status, map[string]any{"operation": c.operation})
		event.Context = Context{CWD: Text("/Users/test/project")}
		if strings.HasPrefix(c.kind, "ssh.") {
			event.Context.HostAlias = Text("Production")
		}
		if c.kind == "git.operation" {
			event.Context.RepoPath = Text("/Users/test/project")
		}
		if strings.HasPrefix(c.kind, "snippet.") {
			event.Metadata["display_name"] = "Deploy preview"
		}
		if c.kind == "ssh.transfer" {
			event.Metadata["display_name"] = "archive.zip"
			event.Metadata["destination_name"] = "/srv/uploads"
		}
		if c.kind == "terminal.lost" {
			event.DiagnosticCode = "server_restarted"
		}
		if c.kind == "remote_server.reconnect_gave_up" {
			event.DiagnosticCode = "reconnect_gave_up"
			event.Metadata["display_name"], event.Metadata["code"] = "Production", "connection_lost"
		}
		if err := a.Write(context.Background(), event); err != nil {
			t.Fatal(err)
		}
		// Read through the public history API, exercising the SQL schema and decoder.
		page := activityRead(t, a, "activity.history", `{"limit":100}`).(Page)
		var found *Record
		for j := range page.Events {
			if page.Events[j].ID == event.ID {
				found = &page.Events[j]
				break
			}
		}
		if found == nil || found.Summary != c.want {
			t.Fatalf("%s: got %+v; want %s", c.kind, found, c.want)
		}
		if found.Context.CWD == nil || *found.Context.CWD != "/Users/test/project" {
			t.Fatal("display context was not persisted")
		}
		if c.kind == "ssh.transfer" && found.Metadata["destination_name"] != "/srv/uploads" {
			t.Fatal("missing transfer destination")
		}
		if c.kind == "remote_server.reconnect_gave_up" && found.Metadata["code"] != "connection_lost" {
			t.Fatal("missing last reconnect failure code")
		}
	}
}

func TestGitActivityLabelsNeverCopyArguments(t *testing.T) {
	for _, operation := range []string{"apply", "fetch", "pull", "push", "commit", "add", "reset", "restore", "checkout", "switch", "branch", "merge", "rebase", "cherry-pick", "revert", "stash", "tag", "remote", "clean", "rm", "mv", "init", "clone"} {
		req := gitrepository.Request{Method: "git.run", Arguments: []string{"--literal-pathspecs", operation, "PRIVATE_ARGUMENT"}}
		got := GitOperation(req)
		if got != operation {
			t.Fatal(operation, got)
		}
		event := activityEvent("label", "failed")
		event.Metadata["operation"] = got
		if summary := hostActivitySummary(event); strings.Contains(summary, "PRIVATE") || strings.Contains(summary, "Git change") {
			t.Fatal(operation, summary)
		}
	}
	if got := GitOperation(gitrepository.Request{Method: "git.run", Arguments: []string{"PRIVATE_COMMAND"}}); got != "mutation" {
		t.Fatal(got)
	}
	for method, want := range map[string]string{"git.replace": "replace_file", "git.conflictStage": "resolve_conflict", "github.http": "github_mutation"} {
		if got := GitOperation(gitrepository.Request{Method: method}); got != want {
			t.Fatal(method, got)
		}
	}
}
