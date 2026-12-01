package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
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
		event := ownerEvent(fmt.Sprintf("event-%d", i), fmt.Sprintf("op-%d", i), c.category, c.kind, c.status, map[string]any{"operation": c.operation})
		event.Context = hostActivityContext{CWD: activityText("/Users/test/project")}
		if strings.HasPrefix(c.kind, "ssh.") {
			event.Context.HostAlias = activityText("Production")
		}
		if c.kind == "git.operation" {
			event.Context.RepoPath = activityText("/Users/test/project")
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
		if err := a.write(context.Background(), event); err != nil {
			t.Fatal(err)
		}
		// Read through the public history API, exercising the SQL schema and decoder.
		page := activityRead(t, a, "activity.history", `{"limit":100}`).(hostActivityPage)
		var found *hostActivityRecord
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

func TestActivityDisplaySanitizesBoundsAndNeverEntersTrace(t *testing.T) {
	h := ownerActivityHost(t)
	h.trace = newHostTrace(t.TempDir(), h.identity)
	event := activityEvent("display", "started")
	path := "/Users/test/" + strings.Repeat("long/", 80) + "project"
	event.Context = hostActivityContext{RepoPath: activityText(path), HostAlias: activityText("ssh://user:PRIVATE_PASSWORD@host?token=PRIVATE_TOKEN"), PaneTitle: activityText("Title\n\x1b[31m password=PRIVATE_TITLE"), ScopeType: activityText("repo"), ScopeID: activityText(path)}
	event.Metadata["display_name"] = "Deploy\nBearer PRIVATE_BEARER token=PRIVATE_LABEL ghp_PRIVATE_GITHUB"
	event.Metadata["source_name"] = "PRIVATE_SOURCE"
	event.Metadata["destination_name"] = "PRIVATE_DESTINATION"
	event.Metadata["command"] = "PRIVATE_COMMAND"
	h.recordOwnerEvent(event)
	page := activityRead(t, h.activity, "activity.history", `{"limit":10}`).(hostActivityPage)
	if len(page.Events) != 1 {
		t.Fatal(page)
	}
	row := page.Events[0]
	data, _ := json.Marshal(row)
	for _, secret := range []string{"PRIVATE_PASSWORD", "PRIVATE_TOKEN", "PRIVATE_TITLE", "PRIVATE_BEARER", "PRIVATE_LABEL", "PRIVATE_GITHUB", "PRIVATE_COMMAND"} {
		if strings.Contains(string(data), secret) {
			t.Fatalf("persisted secret %s", secret)
		}
	}
	if row.Context.RepoPath == nil || *row.Context.RepoPath != path {
		t.Fatal("lost full repository path")
	}
	trace, err := os.ReadFile(h.trace.path)
	if err != nil || strings.Contains(string(trace), "PRIVATE_") || strings.Contains(string(trace), "/Users/test") || strings.Contains(string(trace), "display_name") {
		t.Fatalf("display context leaked into trace: %s %v", trace, err)
	}
	final := event
	final.Status = "failed"
	final.DurationMS = new(int64)
	*final.DurationMS = 123
	h.recordOwnerEvent(final)
	h.recordOwnerEvent(final)
	rows := ownerActivityRows(t, h)
	if len(rows) != 1 || rows[0].OccurredAt != row.OccurredAt || rows[0].DurationMS == nil || *rows[0].DurationMS != 123 || rows[0].Metadata["producer_kind"] != "server" || rows[0].Metadata["operation_id"] != "display" {
		t.Fatal(rows)
	}
	if !strings.HasSuffix(rows[0].Summary, " · failed") || len([]rune(rows[0].Summary)) > 200 {
		t.Fatal("status clipped from summary", rows[0].Summary)
	}
	conflicting := final
	conflicting.Context.RepoPath = activityText("/other")
	if err := h.activity.write(context.Background(), conflicting); !errors.Is(err, errActivityConflict) {
		t.Fatal("context mutation changed completed receipt", err)
	}
	// Restart reconciliation keeps the label and context as well as producer epoch.
	pending := activityEvent("pending-display", "started")
	pending.Context.RepoPath = activityText(path)
	if err := h.activity.write(context.Background(), pending); err != nil {
		t.Fatal(err)
	}
	next := newHostActivity(h.storage, hostIdentity{h.identity.ServerID, "next-epoch"})
	if err := next.storageReady(context.Background()); err != nil {
		t.Fatal(err)
	}
	page = activityRead(t, next, "activity.history", `{"limit":10}`).(hostActivityPage)
	for _, r := range page.Events {
		if r.ID == pending.ID && (!strings.Contains(r.Summary, "Git fetch: project") || !strings.Contains(r.Summary, "interrupted") || r.Context.RepoPath == nil || *r.Context.RepoPath != path || r.Metadata["epoch"] != h.identity.Epoch) {
			t.Fatal(r)
		}
	}
}

func TestGitActivityLabelsNeverCopyArguments(t *testing.T) {
	for _, operation := range []string{"apply", "fetch", "pull", "push", "commit", "add", "reset", "restore", "checkout", "switch", "branch", "merge", "rebase", "cherry-pick", "revert", "stash", "tag", "remote", "clean", "rm", "mv", "init", "clone"} {
		req := gitrepository.Request{Method: "git.run", Arguments: []string{"--literal-pathspecs", operation, "PRIVATE_ARGUMENT"}}
		got := gitActivityOperation(req)
		if got != operation {
			t.Fatal(operation, got)
		}
		event := activityEvent("label", "failed")
		event.Metadata["operation"] = got
		if summary := hostActivitySummary(event); strings.Contains(summary, "PRIVATE") || strings.Contains(summary, "Git change") {
			t.Fatal(operation, summary)
		}
	}
	if got := gitActivityOperation(gitrepository.Request{Method: "git.run", Arguments: []string{"PRIVATE_COMMAND"}}); got != "mutation" {
		t.Fatal(got)
	}
	for method, want := range map[string]string{"git.replace": "replace_file", "git.conflictStage": "resolve_conflict", "github.http": "github_mutation"} {
		if got := gitActivityOperation(gitrepository.Request{Method: method}); got != want {
			t.Fatal(method, got)
		}
	}
}

func TestOwnerSSHProfileFailuresHaveSafeReceipts(t *testing.T) {
	h := ownerActivityHost(t)
	// Simulate a write failure after the database has started.
	if err := h.storage.withDatabase(context.Background(), func(db *sql.DB) error {
		_, err := db.Exec(`CREATE TRIGGER reject_profile BEFORE INSERT ON ssh_profiles
			BEGIN SELECT RAISE(ABORT, 'fixture write failure'); END`)
		return err
	}); err != nil {
		t.Fatal(err)
	}
	_, code := h.executeSSHProfiles(context.Background(), "ssh.profiles.create", json.RawMessage(`{"draft":{"displayName":"Production","address":"host","setEnv":[{"name":"TOKEN","value":"PRIVATE_ENV"}]}}`))
	if code != "storage_unavailable" {
		t.Fatal(code)
	}
	rows := ownerActivityRows(t, h)
	if len(rows) != 1 || rows[0].Status != "failed" || !strings.Contains(rows[0].Summary, "Create SSH profile: Production") {
		t.Fatal(rows)
	}
	data, _ := json.Marshal(rows)
	if strings.Contains(string(data), "PRIVATE_ENV") {
		t.Fatal("environment copied into receipt")
	}
	for _, outcome := range []string{"missing", "stale", "unavailable", "local_authentication_required"} {
		h.recordSSHProfileMutation("ssh.profiles.delete", nil, sshProfileMutationResult{Outcome: outcome}, "", "Production")
	}
	rows = ownerActivityRows(t, h)
	if len(rows) != 5 {
		t.Fatal(rows)
	}
	for _, r := range rows {
		if strings.HasPrefix(r.EventType, "ssh.profile.") && r.Context.ScopeType != nil && *r.Context.ScopeType != "host" {
			t.Fatal(r)
		}
	}
	// Read-only methods must not create another event, even when they fail.
	_, _ = h.executeSSHProfiles(context.Background(), "ssh.profiles.list", json.RawMessage(`{}`))
	if len(ownerActivityRows(t, h)) != 5 {
		t.Fatal("profile polling created events")
	}
}

func TestOwnerSnippetDeleteLabelDoesNotValidateUnrelatedLegacyDates(t *testing.T) {
	h := ownerActivityHost(t)
	err := h.storage.withDatabase(context.Background(), func(db *sql.DB) error {
		_, err := db.Exec(`INSERT INTO snippets VALUES('legacy','Old snippet','PRIVATE_BODY','legacy-date','legacy-date')`)
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	_, code := h.writeSnippetOperation(context.Background(), "delete", strings.NewReader(`{"id":"legacy"}`), io.Discard, "delete-legacy")
	rows := ownerActivityRows(t, h)
	if code != "" || len(rows) != 1 || rows[0].Status != "succeeded" || !strings.Contains(rows[0].Summary, "Delete snippet: Old snippet") {
		t.Fatal(code, rows)
	}
}

func TestOwnerSSHProfileActivityWithNativeSchema(t *testing.T) {
	h := nativeSSHHost(t)
	// nativeSSHHost copies the database into the test's own temporary directory.
	if err := h.storage.withDatabase(context.Background(), func(db *sql.DB) error { _, err := db.Exec("DELETE FROM activity_events"); return err }); err != nil {
		t.Fatal(err)
	}
	result, code := h.executeSSHProfiles(context.Background(), "ssh.profiles.create", json.RawMessage(`{"draft":{"displayName":"Activity test host","address":"example.invalid","identityFilePaths":[],"tags":[],"setEnv":[]}}`))
	mutation, ok := result.(sshProfileMutationResult)
	if code != "" || !ok || mutation.Profile == nil {
		t.Fatal(code, result)
	}
	profile := mutation.Profile
	// Lowercase IDs are already supported by owner mutations. Labels must match.
	payload, _ := json.Marshal(map[string]any{"id": strings.ToLower(profile.ID), "expectedRevision": profile.Revision, "isFavorite": true})
	result, code = h.executeSSHProfiles(context.Background(), "ssh.profiles.favorite", payload)
	mutation, _ = result.(sshProfileMutationResult)
	if code != "" || mutation.Profile == nil {
		t.Fatal(code, result)
	}
	profile = mutation.Profile
	// A stale revision gets an explicit blocked receipt instead of a success.
	_, code = h.executeSSHProfiles(context.Background(), "ssh.profiles.favorite", payload)
	if code != "" {
		t.Fatal(code)
	}
	payload, _ = json.Marshal(map[string]any{"id": strings.ToLower(profile.ID), "expectedRevision": profile.Revision})
	_, code = h.executeSSHProfiles(context.Background(), "ssh.profiles.delete", payload)
	if code != "" {
		t.Fatal(code)
	}
	rows := activityRead(t, h.activity, "activity.history", `{"limit":100}`).(hostActivityPage).Events
	if len(rows) != 4 {
		t.Fatal(rows)
	}
	statuses := map[string]int{}
	for _, r := range rows {
		statuses[r.Status]++
		if !strings.Contains(r.Summary, "Activity test host") || r.Context.HostAlias == nil || *r.Context.HostAlias != "Activity test host" || r.Metadata["producer_kind"] != "server" {
			t.Fatal(r)
		}
	}
	if statuses["succeeded"] != 3 || statuses["blocked"] != 1 {
		t.Fatal(statuses)
	}
}

func TestOwnerSSHProfileExchangeRecordsCreateUpdateOnce(t *testing.T) {
	h := nativeSSHHost(t)
	if err := h.storage.withDatabase(context.Background(), func(db *sql.DB) error { _, err := db.Exec("DELETE FROM activity_events"); return err }); err != nil {
		t.Fatal(err)
	}
	payload := []byte(`{"draft":{"displayName":"Exchange host","address":"example.invalid","identityFilePaths":[],"tags":[],"setEnv":[]}}`)
	var profile *sshProfile
	for _, method := range []string{"ssh.profiles.create", "ssh.profiles.update"} {
		if profile != nil {
			payload, _ = json.Marshal(map[string]any{"id": profile.ID, "expectedRevision": profile.Revision, "draft": sshProfileDraft{DisplayName: "Exchange host", Address: "example.invalid"}})
		}
		id := sshExchangeStage(t, h, method, payload)
		for range 2 {
			if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: id}); reply.Error != nil {
				t.Fatal(reply.Error)
			}
		}
		data, _ := sshExchangeResult(t, h, id)
		var mutation sshProfileMutationResult
		if err := json.Unmarshal(data, &mutation); err != nil || mutation.Outcome != "succeeded" || mutation.Profile == nil {
			t.Fatal(err, mutation)
		}
		profile = mutation.Profile
	}
	rows := activityRead(t, h.activity, "activity.history", `{"limit":100}`).(hostActivityPage).Events
	if len(rows) != 2 {
		t.Fatal(rows)
	}
	kinds := map[string]bool{}
	for _, row := range rows {
		kinds[row.EventType] = true
		if row.Status != "succeeded" || !strings.Contains(row.Summary, "Exchange host") {
			t.Fatal(row)
		}
	}
	if !kinds["ssh.profile.create"] || !kinds["ssh.profile.update"] {
		t.Fatal(kinds)
	}
}
