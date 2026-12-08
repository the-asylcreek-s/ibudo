package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"os"
	"strings"
	"testing"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
	"ibudo-terminal-server/internal/trace"
)

func TestActivityDisplaySanitizesBoundsAndNeverEntersTrace(t *testing.T) {
	t.Parallel()
	h := ownerActivityHost(t)
	h.trace = trace.New(t.TempDir(), h.identity)
	event := activityEvent("display", "started")
	path := "/Users/test/" + strings.Repeat("long/", 80) + "project"
	event.Context = activity.Context{RepoPath: activity.Text(path), HostAlias: activity.Text("ssh://user:PRIVATE_PASSWORD@host?token=PRIVATE_TOKEN"), PaneTitle: activity.Text("Title\n\x1b[31m password=PRIVATE_TITLE"), ScopeType: activity.Text("repo"), ScopeID: activity.Text(path)}
	event.Metadata["display_name"] = "Deploy\nBearer PRIVATE_BEARER token=PRIVATE_LABEL ghp_PRIVATE_GITHUB"
	event.Metadata["source_name"] = "PRIVATE_SOURCE"
	event.Metadata["destination_name"] = "PRIVATE_DESTINATION"
	event.Metadata["command"] = "PRIVATE_COMMAND"
	h.recordOwnerEvent(event)
	page := activityRead(t, h.activity, "activity.history", `{"limit":10}`).(activity.Page)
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
	trace, err := os.ReadFile(h.trace.Path())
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
	conflicting.Context.RepoPath = activity.Text("/other")
	if err := h.activity.Write(context.Background(), conflicting); !errors.Is(err, activity.ErrConflict) {
		t.Fatal("context mutation changed completed receipt", err)
	}
	// Restart reconciliation keeps the label and context as well as producer epoch.
	pending := activityEvent("pending-display", "started")
	pending.Context.RepoPath = activity.Text(path)
	if err := h.activity.Write(context.Background(), pending); err != nil {
		t.Fatal(err)
	}
	next := activity.New(h.storage, hostapi.Identity{ServerID: h.identity.ServerID, Epoch: "next-epoch"})
	if err := next.StorageReady(context.Background()); err != nil {
		t.Fatal(err)
	}
	page = activityRead(t, next, "activity.history", `{"limit":10}`).(activity.Page)
	for _, r := range page.Events {
		if r.ID == pending.ID && (!strings.Contains(r.Summary, "Git fetch: project") || !strings.Contains(r.Summary, "interrupted") || r.Context.RepoPath == nil || *r.Context.RepoPath != path || r.Metadata["epoch"] != h.identity.Epoch) {
			t.Fatal(r)
		}
	}
}

func TestOwnerSSHProfileFailuresHaveSafeReceipts(t *testing.T) {
	t.Parallel()
	h := ownerActivityHost(t)
	// Simulate a write failure after the database has started.
	if err := h.storage.WithDatabase(context.Background(), func(db *sql.DB) error {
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
		h.recordSSHProfileMutation("ssh.profiles.delete", nil, sshprofile.MutationResult{Outcome: outcome}, "", "Production")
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
	t.Parallel()
	h := ownerActivityHost(t)
	err := h.storage.WithDatabase(context.Background(), func(db *sql.DB) error {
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
