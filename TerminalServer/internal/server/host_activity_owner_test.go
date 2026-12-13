package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
)

func TestActivityOwnerRPC(t *testing.T) {
	t.Parallel()
	a, store, identity := activityFixture(t)
	h := &hostServices{identity: identity, activity: a, storage: store, changed: make(chan struct{})}
	peer := context.Background()
	owner := context.WithValue(peer, hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	call := func(ctx context.Context, method, payload string) hostapi.Response {
		return h.execute(ctx, hostapi.Request{Version: hostapi.Version, ID: "activity-test", Identity: &h.identity, Method: method, Payload: json.RawMessage(payload)})
	}
	expect := func(t *testing.T, result hostapi.Response, code string) {
		t.Helper()
		got := ""
		if result.Error != nil {
			got = result.Error.Code
		}
		if got != code {
			t.Fatalf("code = %q, want %q", got, code)
		}
	}
	now := activity.Timestamp(time.Now())
	appendEvent := `{"id":"gui-event","producerInstance":"test-gui","occurredAt":"` + now + `","category":"github","eventType":"github.operation","severity":"info","status":"started","summary":"Starting","message":"Original message","attentionState":"unread","context":{"repoPath":"/repo"},"metadata":{"display_name":"Repository","producer_kind":"server"},"traceID":"trace"}`
	reclassify := `{"id":"gui-event","expectedCategory":"github","eventType":"github.operation_failed","severity":"error","status":"failed","summary":"Failed","diagnosticCode":"example","metadata":{"retryable":true}}`

	t.Run("forwarded peer", func(t *testing.T) {
		expect(t, call(peer, "activity.append", appendEvent), "local_owner_required")
		expect(t, call(peer, "activity.reclassify", reclassify), "local_owner_required")
	})
	t.Run("bad input", func(t *testing.T) {
		expect(t, call(owner, "activity.append", strings.Replace(appendEvent, `"github"`, `"other"`, 1)), "invalid_request")
		expect(t, call(owner, "activity.append", strings.Replace(appendEvent, "Starting", strings.Repeat("x", 128*1024), 1)), "activity_record_too_large")
		expect(t, call(owner, "activity.append", strings.Replace(appendEvent, `"Repository"`, `{"private":"value"}`, 1)), "invalid_request")
		expect(t, call(owner, "activity.reclassify", strings.Replace(reclassify, `"failed"`, `"other"`, 1)), "invalid_request")
		if h.currentRevision() != 0 {
			t.Fatal("rejected writes invalidated history")
		}
	})
	t.Run("append then reclassify", func(t *testing.T) {
		expect(t, call(owner, "activity.reclassify", reclassify), "activity_missing")
		write := call(owner, "activity.append", appendEvent)
		expect(t, write, "")
		if write.Revision != 1 {
			t.Fatalf("append revision = %d", write.Revision)
		}
		expect(t, call(owner, "activity.append", appendEvent), "activity_conflict")
		write = call(owner, "activity.reclassify", reclassify)
		expect(t, write, "")
		if write.Revision != 2 {
			t.Fatalf("reclassify revision = %d", write.Revision)
		}
		read := call(peer, "activity.get", `{"id":"gui-event"}`)
		expect(t, read, "")
		var reply struct{ Event activity.Record }
		if err := json.Unmarshal(read.Result, &reply); err != nil {
			t.Fatal(err)
		}
		got := reply.Event
		if got.ID != "gui-event" || got.OccurredAt != now || got.Status != "failed" || got.DiagnosticCode == nil || *got.DiagnosticCode != "example" || got.Metadata["retryable"] != true || got.Metadata["producer_kind"] != "client" || got.AttentionState != "unread" || got.TraceID == nil || *got.TraceID != "trace" || got.Message == nil || *got.Message != "Original message" || got.Context.RepoPath == nil || *got.Context.RepoPath != "/repo" {
			t.Fatalf("unexpected reclassified record: %+v", got)
		}
	})
	t.Run("cannot reclassify server event", func(t *testing.T) {
		if err := a.Write(owner, activityEvent("server-event", "started")); err != nil {
			t.Fatal(err)
		}
		payload := strings.NewReplacer("gui-event", "server-event", "github", "git").Replace(reclassify)
		expect(t, call(owner, "activity.reclassify", payload), "activity_foreign_producer")
	})
	t.Run("retention", func(t *testing.T) {
		a.PruneEvery = 1 // prune on the next append, not after the default batch
		err := store.WithDatabase(owner, func(db *sql.DB) error {
			_, err := db.Exec(`
				WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<10000)
				INSERT INTO activity_events(id,occurred_at,category,event_type,severity,status,summary,attention_state,metadata)
				SELECT printf('fixture-%05d',x),?,'system','fixture','info','succeeded','Fixture','none','{}' FROM n
				UNION ALL SELECT 'expired',?,'system','fixture','info','succeeded','Fixture','none','{}'
			`, activity.Timestamp(time.Now().Add(-time.Hour)), activity.Timestamp(time.Now().Add(-31*24*time.Hour)))
			return err
		})
		if err != nil {
			t.Fatal(err)
		}
		expect(t, call(owner, "activity.append", strings.NewReplacer("gui-event", "newest", now, activity.Timestamp(time.Now().Add(time.Second))).Replace(appendEvent)), "")
		for _, id := range []string{"fixture-00001", "expired"} {
			reply := call(peer, "activity.get", `{"id":"`+id+`"}`)
			if string(reply.Result) != `{"event":null}` {
				t.Fatalf("%s survived retention: %s", id, reply.Result)
			}
		}
		reply := call(peer, "activity.history", `{"limit":1}`)
		if !strings.Contains(string(reply.Result), `"id":"newest"`) {
			t.Fatalf("new event not first: %s", reply.Result)
		}
	})
}

func TestStorageStatusRPC(t *testing.T) {
	t.Parallel()
	a, store, identity := activityFixture(t)
	h := &hostServices{identity: identity, storage: store, changed: make(chan struct{})}
	peer := context.Background()
	owner := context.WithValue(peer, hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	call := func(ctx context.Context, payload string) hostapi.Response {
		return h.execute(ctx, hostapi.Request{Version: hostapi.Version, ID: "status-test", Identity: &h.identity, Method: "storage.status", Payload: json.RawMessage(payload)})
	}
	if err := a.Write(owner, activityEvent("fixture", "failed")); err != nil {
		t.Fatal(err)
	}
	err := store.WithDatabase(owner, func(db *sql.DB) error {
		_, err := db.Exec("CREATE TABLE private_table(value TEXT)")
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	if result := call(peer, `{}`); result.Error == nil || result.Error.Code != "local_owner_required" {
		t.Fatalf("forwarded status: %+v", result)
	}
	if result := call(owner, `{"tables":["private_table"]}`); result.Error == nil || result.Error.Code != "invalid_request" {
		t.Fatalf("accepted caller-supplied tables: %+v", result)
	}
	for _, includeRowCounts := range []bool{false, true} {
		payload, _ := json.Marshal(map[string]bool{"includeRowCounts": includeRowCounts})
		result := call(owner, string(payload))
		if result.Error != nil || result.Revision != 0 {
			t.Fatalf("status: %+v", result)
		}
		var reply struct {
			SchemaVersion            int
			AppliedMigrationVersions []int
			TableCount               int
			RowCounts                map[string]int
		}
		if err := json.Unmarshal(result.Result, &reply); err != nil {
			t.Fatal(err)
		}
		if reply.SchemaVersion != storage.SchemaVersion || len(reply.AppliedMigrationVersions) != storage.SchemaVersion || reply.TableCount != len(hostStatusTables) {
			t.Fatalf("unexpected status: %+v", reply)
		}
		if includeRowCounts {
			if len(reply.RowCounts) != len(hostStatusTables) || reply.RowCounts["activity_events"] != 1 || reply.RowCounts["schema_migrations"] != storage.SchemaVersion {
				t.Fatalf("unexpected row counts: %+v", reply)
			}
		} else if len(reply.RowCounts) != 0 {
			t.Fatal("summary sent row counts")
		}
	}
}
