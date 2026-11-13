package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"
)

func activityFixture(t *testing.T) (*hostActivity, hostStorageBinding) {
	t.Helper()
	storage, binding := storageFixture(t)
	err := storage.withDatabase(context.Background(), func(db *sql.DB) error {
		_, err := db.Exec(`CREATE TABLE activity_events(id TEXT PRIMARY KEY,occurred_at TEXT NOT NULL,category TEXT NOT NULL,event_type TEXT NOT NULL,severity TEXT NOT NULL,status TEXT NOT NULL,summary TEXT NOT NULL,message TEXT,action_id TEXT,diagnostic_code TEXT,recovery TEXT,duration_ms INTEGER,attention_state TEXT NOT NULL,workspace_id TEXT,workspace_tab_id TEXT,pane_id TEXT,pane_index_at_creation INTEGER,pane_kind TEXT,pane_title TEXT,cwd TEXT,repo_path TEXT,host_alias TEXT,remote_context TEXT,scope_type TEXT,scope_id TEXT,metadata TEXT NOT NULL,trace_id TEXT,span_id TEXT)`)
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	return newHostActivity(storage, hostIdentity{"owner", "epoch"}), binding
}

func activityEvent(id, status string) hostActivityEvent {
	return hostActivityEvent{ID: id, OperationID: id, Category: "git", EventType: "git.operation", Severity: "info", Status: status, Metadata: map[string]any{"operation": "fetch"}}
}

func activityRead(t *testing.T, a *hostActivity, method, payload string) any {
	t.Helper()
	result, code := a.execute(context.Background(), method, json.RawMessage(payload))
	if code != "" {
		t.Fatal(code)
	}
	return result
}

func TestActivityOwnerWriteUpdatesOnceAndProtectsForeignRows(t *testing.T) {
	a, _ := activityFixture(t)
	ctx := context.Background()
	event := activityEvent("operation", "started")
	if err := a.write(ctx, event); err != nil {
		t.Fatal(err)
	}
	page := activityRead(t, a, "activity.history", `{"limit":10}`).(hostActivityPage)
	started := page.Events[0]
	if err := a.storage.withDatabase(ctx, func(db *sql.DB) error {
		_, err := db.Exec(`UPDATE activity_events SET attention_state='unread' WHERE id='operation'`)
		return err
	}); err != nil {
		t.Fatal(err)
	}
	event.Status = "succeeded"
	if err := a.write(ctx, event); err != nil {
		t.Fatal(err)
	}
	if err := a.write(ctx, event); err != nil {
		t.Fatal(err)
	}
	retry := activityEvent("operation", "started")
	if err := a.write(ctx, retry); err != nil {
		t.Fatal(err)
	}
	page = activityRead(t, a, "activity.history", `{"limit":10}`).(hostActivityPage)
	if len(page.Events) != 1 || page.Events[0].Status != "succeeded" || page.Events[0].OccurredAt != started.OccurredAt || page.Events[0].AttentionState != "unread" {
		t.Fatal(page)
	}
	event.Status = "failed"
	if !errors.Is(a.write(ctx, event), errActivityConflict) {
		t.Fatal("conflicting completion accepted")
	}
	event.OperationID = "other"
	if !errors.Is(a.write(ctx, event), errActivityConflict) {
		t.Fatal("conflicting identity accepted")
	}
	if err := a.storage.withDatabase(ctx, func(db *sql.DB) error {
		_, err := db.Exec(`UPDATE activity_events SET metadata='{}' WHERE id='operation'`)
		return err
	}); err != nil {
		t.Fatal(err)
	}
	if !errors.Is(a.write(ctx, event), errActivityConflict) {
		t.Fatal("legacy ownership stolen")
	}
	if a.health().Failures != 3 {
		t.Fatal(a.health())
	}
}

func TestActivityMetadataPrivacyAndReconciliation(t *testing.T) {
	a, _ := activityFixture(t)
	ctx := context.Background()
	event := activityEvent("pending", "started")
	event.Metadata = map[string]any{"operation": "fetch", "argv": "secret", "stderr": "secret", "snippet_body": "secret", "environment": "secret", "code": "has spaces secret", "bytes": 42, "uncertain": true, "producer_kind": "client"}
	if err := a.write(ctx, event); err != nil {
		t.Fatal(err)
	}
	finished := activityEvent("finished", "succeeded")
	if err := a.write(ctx, finished); err != nil {
		t.Fatal(err)
	}
	next := newHostActivity(a.storage, hostIdentity{"owner", "new-epoch"})
	if err := next.storageReady(ctx); err != nil {
		t.Fatal(err)
	}
	if err := next.storageReady(ctx); err != nil {
		t.Fatal(err)
	}
	page := activityRead(t, next, "activity.history", `{"limit":10}`).(hostActivityPage)
	data, _ := json.Marshal(page)
	if strings.Contains(string(data), "secret") {
		t.Fatal("private value persisted", string(data))
	}
	for _, r := range page.Events {
		if r.ID == "pending" && (r.Status != "blocked" || r.Metadata["outcome"] != "interrupted_unknown" || r.Metadata["epoch"] != "epoch") {
			t.Fatal(r)
		}
		if r.ID == "finished" && r.Status != "succeeded" {
			t.Fatal(r)
		}
	}
	if err := next.write(ctx, event); !errors.Is(err, errActivityConflict) {
		t.Fatal("foreign epoch accepted", err)
	}
}

func TestActivityHistoryFiltersOrderAndExternalUpdates(t *testing.T) {
	a, _ := activityFixture(t)
	ctx := context.Background()
	now := time.Now().UTC().Truncate(time.Millisecond)
	for _, id := range []string{"a", "b", "c"} {
		event := activityEvent(id, "succeeded")
		event.OccurredAt = now
		if err := a.write(ctx, event); err != nil {
			t.Fatal(err)
		}
	}
	if err := a.storage.withDatabase(ctx, func(db *sql.DB) error {
		_, err := db.Exec(`UPDATE activity_events SET action_id='action',pane_id='pane',repo_path='/repo',host_alias='host',severity='warning',status='failed',metadata='malformed' WHERE id='b'`)
		return err
	}); err != nil {
		t.Fatal(err)
	}
	payload, _ := json.Marshal(map[string]any{"limit": 10, "filter": hostActivityFilter{Category: "git", Severity: "warning", Status: "failed", ActionID: "action", PaneID: "pane", RepoPath: "/repo", HostAlias: "host", Since: activityTimestamp(now), Until: activityTimestamp(now)}})
	result, code := a.execute(ctx, "activity.history", payload)
	if code != "" {
		t.Fatal(code)
	}
	page := result.(hostActivityPage)
	if len(page.Events) != 1 || page.Events[0].ID != "b" || len(page.Events[0].Metadata) != 0 {
		t.Fatal(page)
	}
	page = activityRead(t, a, "activity.history", `{"limit":1}`).(hostActivityPage)
	if page.Events[0].ID != "c" || !page.HasMore || page.NextOffset != 1 {
		t.Fatal(page)
	}
	page = activityRead(t, a, "activity.history", `{"limit":1,"offset":1}`).(hostActivityPage)
	if page.Events[0].ID != "b" || !page.HasMore {
		t.Fatal(page)
	}
	if err := a.storage.withDatabase(ctx, func(db *sql.DB) error { _, err := db.Exec(`DELETE FROM activity_events WHERE id='c'`); return err }); err != nil {
		t.Fatal(err)
	}
	page = activityRead(t, a, "activity.history", `{"limit":1}`).(hostActivityPage)
	if page.Events[0].ID != "b" {
		t.Fatal("cached stale prefix", page)
	}
	get := activityRead(t, a, "activity.get", `{"id":"a"}`)
	data, _ := json.Marshal(get)
	if !strings.Contains(string(data), `"id":"a"`) {
		t.Fatal(string(data))
	}
	data, _ = json.Marshal(activityRead(t, a, "activity.get", `{"id":"missing"}`))
	if string(data) != `{"event":null}` {
		t.Fatal(string(data))
	}
}

func TestActivityByteBoundAndRetention(t *testing.T) {
	a, _ := activityFixture(t)
	ctx := context.Background()
	if err := a.storage.withDatabase(ctx, func(db *sql.DB) error {
		tx, err := db.Begin()
		if err != nil {
			return err
		}
		defer tx.Rollback()
		for i := 0; i < 10002; i++ {
			_, err = tx.Exec(`INSERT INTO activity_events(id,occurred_at,category,event_type,severity,status,summary,attention_state,metadata) VALUES(?,?,'system','test','info','succeeded','retained','none','{}')`, i, activityTimestamp(time.Now()))
			if err != nil {
				return err
			}
		}
		_, err = tx.Exec(`INSERT INTO activity_events(id,occurred_at,category,event_type,severity,status,summary,attention_state,metadata) VALUES('old',?,'system','test','info','succeeded','old','none','{}')`, activityTimestamp(time.Now().Add(-31*24*time.Hour)))
		if err != nil {
			return err
		}
		return tx.Commit()
	}); err != nil {
		t.Fatal(err)
	}
	if err := a.write(ctx, activityEvent("latest", "succeeded")); err != nil {
		t.Fatal(err)
	}
	if err := a.storage.withDatabase(ctx, func(db *sql.DB) error {
		var count int
		err := db.QueryRow(`SELECT COUNT(*) FROM activity_events`).Scan(&count)
		if count != 10000 {
			t.Fatal(count)
		}
		return err
	}); err != nil {
		t.Fatal(err)
	}
	if err := a.storage.withDatabase(ctx, func(db *sql.DB) error {
		_, err := db.Exec(`UPDATE activity_events SET summary=?`, strings.Repeat("x", 40000))
		return err
	}); err != nil {
		t.Fatal(err)
	}
	page := activityRead(t, a, "activity.history", `{"limit":10000}`).(hostActivityPage)
	data, _ := json.Marshal(page)
	if len(data) > hostActivityPageBytes || !page.HasMore || len(page.Events) == 0 {
		t.Fatal(len(data), len(page.Events), page.HasMore)
	}
	if err := a.storage.withDatabase(ctx, func(db *sql.DB) error {
		_, err := db.Exec(`UPDATE activity_events SET summary=? WHERE id='latest'`, strings.Repeat("x", hostPayloadLimit))
		return err
	}); err != nil {
		t.Fatal(err)
	}
	if _, code := a.execute(ctx, "activity.get", json.RawMessage(`{"id":"latest"}`)); code != "activity_record_too_large" {
		t.Fatal(code)
	}
}

func TestActivityPendingBootstrapAndBoundedFailureHealth(t *testing.T) {
	a, _ := activityFixture(t)
	ctx := context.Background()
	storage := a.storage
	a.storage = newHostStorage(t.TempDir(), "owner")
	for i := 0; i < hostActivityPendingLimit+2; i++ {
		event := activityEvent("event/"+time.Unix(int64(i), 0).UTC().Format("150405"), "started")
		if !errors.Is(a.write(ctx, event), errStorageBootstrapRequired) {
			t.Fatal("missing binding accepted")
		}
	}
	health := a.health()
	if health.Pending != hostActivityPendingLimit || health.Dropped != 2 || health.LastCode != "storage_bootstrap_required" {
		t.Fatal(health)
	}
	a.storage = storage
	if err := a.storageReady(ctx); err != nil {
		t.Fatal(err)
	}
	if a.health().Pending != 0 {
		t.Fatal(a.health())
	}
	page := activityRead(t, a, "activity.history", `{"limit":1000}`).(hostActivityPage)
	if len(page.Events) != hostActivityPendingLimit {
		t.Fatal(len(page.Events))
	}
}

func TestActivityBootstrapCompletionRetriesPreserveOneOutcome(t *testing.T) {
	a, _ := activityFixture(t)
	storage := a.storage
	a.storage = newHostStorage(t.TempDir(), "owner")
	ctx := context.Background()
	started := activityEvent("operation", "started")
	started.OccurredAt = time.Now().Add(-time.Minute)
	if !errors.Is(a.write(ctx, started), errStorageBootstrapRequired) {
		t.Fatal("expected pending start")
	}
	final := activityEvent("operation", "succeeded")
	for _, event := range []hostActivityEvent{final, final, started} {
		if !errors.Is(a.write(ctx, event), errStorageBootstrapRequired) {
			t.Fatal("expected pending retry")
		}
	}
	if health := a.health(); health.Pending != 1 || health.Failures != 4 {
		t.Fatal(health)
	}
	a.storage = storage
	if err := a.storageReady(ctx); err != nil {
		t.Fatal(err)
	}
	page := activityRead(t, a, "activity.history", `{"limit":10}`).(hostActivityPage)
	if len(page.Events) != 1 || page.Events[0].Status != "succeeded" || page.Events[0].OccurredAt != activityTimestamp(started.OccurredAt) {
		t.Fatal(page)
	}
}

func TestActivityBoundCompletionFlushesPendingStartBeforeStorageReady(t *testing.T) {
	a, _ := activityFixture(t)
	storage := a.storage
	a.storage = newHostStorage(t.TempDir(), "owner")
	ctx := context.Background()
	started := activityEvent("operation", "started")
	started.OccurredAt = time.Now().Add(-time.Minute)
	if !errors.Is(a.write(ctx, started), errStorageBootstrapRequired) {
		t.Fatal("expected pending start")
	}
	// Binding is visible before its storageReady callback acquires the writer.
	a.storage = storage
	final := activityEvent("operation", "succeeded")
	if err := a.write(ctx, final); err != nil {
		t.Fatal(err)
	}
	if err := a.storageReady(ctx); err != nil {
		t.Fatal(err)
	}
	page := activityRead(t, a, "activity.history", `{"limit":10}`).(hostActivityPage)
	if len(page.Events) != 1 || page.Events[0].Status != "succeeded" || page.Events[0].OccurredAt != activityTimestamp(started.OccurredAt) {
		t.Fatal(page)
	}
	if a.health().Pending != 0 {
		t.Fatal(a.health())
	}
}

func TestActivityReconciliationLeavesIncompleteOrInconsistentAttributionUntouched(t *testing.T) {
	a, _ := activityFixture(t)
	ctx := context.Background()
	fixtures := map[string]string{
		"missing_instance":    `{"producer_kind":"server","owning_server":"owner","epoch":"epoch"}`,
		"missing_epoch":       `{"producer_kind":"server","owning_server":"owner","producer_instance":"epoch"}`,
		"mismatched_instance": `{"producer_kind":"server","owning_server":"owner","epoch":"epoch","producer_instance":"other"}`,
		"missing_owner":       `{"producer_kind":"server","epoch":"epoch","producer_instance":"epoch"}`,
	}
	for id, metadata := range fixtures {
		if err := a.write(ctx, activityEvent(id, "started")); err != nil {
			t.Fatal(err)
		}
		if err := a.storage.withDatabase(ctx, func(db *sql.DB) error {
			_, err := db.Exec(`UPDATE activity_events SET metadata=? WHERE id=?`, metadata, id)
			return err
		}); err != nil {
			t.Fatal(err)
		}
	}
	next := newHostActivity(a.storage, hostIdentity{"owner", "next"})
	if err := next.storageReady(ctx); err != nil {
		t.Fatal(err)
	}
	page := activityRead(t, next, "activity.history", `{"limit":10}`).(hostActivityPage)
	if len(page.Events) != len(fixtures) {
		t.Fatal(page)
	}
	for _, record := range page.Events {
		if record.Status != "started" || record.DiagnosticCode != nil {
			t.Fatal(record)
		}
		expected := map[string]any{}
		if err := json.Unmarshal([]byte(fixtures[record.ID]), &expected); err != nil {
			t.Fatal(err)
		}
		original, _ := json.Marshal(expected)
		actual, _ := json.Marshal(record.Metadata)
		if string(actual) != string(original) {
			t.Fatal("legacy attribution changed", string(actual), string(original))
		}
	}
}

func TestActivityNativeSchemaInterop(t *testing.T) {
	h := nativeSSHHost(t)
	a := newHostActivity(h.storage, h.identity)
	if err := a.write(context.Background(), activityEvent("native-activity", "succeeded")); err != nil {
		t.Fatal(err)
	}
	page := activityRead(t, a, "activity.history", `{"limit":100}`).(hostActivityPage)
	found := false
	for _, record := range page.Events {
		if record.ID == "native-activity" {
			found = true
		}
	}
	if !found {
		t.Fatal("native schema write missing")
	}
}
