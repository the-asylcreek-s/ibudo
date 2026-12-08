package activity

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"testing"
	"time"

	"ibudo-terminal-server/internal/storage"
)

func TestActivityRetryBurstExhaustsAndNextWriteRecovers(t *testing.T) {
	a, path := activityFixture(t)
	a.RetryBaseDelay = 5 * time.Millisecond
	if err := os.Rename(path, path+".offline"); err != nil {
		t.Fatal(err)
	}
	if err := a.Write(context.Background(), activityEvent("retained", "succeeded")); !errors.Is(err, storage.ErrUnavailable) {
		t.Fatal(err)
	}
	deadline := time.Now().Add(25 * time.Second)
	for {
		a.mu.Lock()
		exhausted := a.retryAttempt == hostActivityRetryLimit && a.retryTimer == nil
		a.mu.Unlock()
		if exhausted {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("retry burst did not stop")
		}
		time.Sleep(20 * time.Millisecond)
	}
	before := a.Health()
	if before.Failures != 1+hostActivityRetryLimit || before.Pending != 1 || before.Dropped != 0 || before.LastCode != "storage_unavailable" {
		t.Fatal(before)
	}
	if err := os.Rename(path+".offline", path); err != nil {
		t.Fatal(err)
	}
	if err := a.Write(context.Background(), activityEvent("next", "succeeded")); err != nil {
		t.Fatal(err)
	}
	page := activityRead(t, a, "activity.history", `{"limit":10}`).(Page)
	if after := a.Health(); after.Pending != 0 || after.Failures != before.Failures || len(page.Events) != 2 {
		t.Fatalf("next owner write did not recover retained evidence: %+v %+v", after, page)
	}
}

func TestActivityConflictingPendingRowDoesNotStrandOtherEvidence(t *testing.T) {
	a, _ := activityFixture(t)
	ctx := context.Background()
	if err := a.Write(ctx, activityEvent("foreign", "succeeded")); err != nil {
		t.Fatal(err)
	}
	if err := a.storage.WithDatabase(ctx, func(db *sql.DB) error {
		_, err := db.Exec(`UPDATE activity_events SET metadata='{}' WHERE id='foreign'`)
		return err
	}); err != nil {
		t.Fatal(err)
	}
	store := a.storage
	a.storage = &storage.Store{}
	a.storage.SetStartupError(storage.ErrUnavailable)
	for _, event := range []Event{activityEvent("foreign", "succeeded"), activityEvent("other", "succeeded")} {
		if err := a.Write(ctx, event); !errors.Is(err, storage.ErrUnavailable) {
			t.Fatal(err)
		}
	}
	a.storage = store
	if err := a.StorageReady(ctx); err != nil {
		t.Fatal(err)
	}
	page := activityRead(t, a, "activity.history", `{"limit":10}`).(Page)
	for _, row := range page.Events {
		if row.ID == "foreign" && len(row.Metadata) != 0 {
			t.Fatal("foreign ownership overwritten", row)
		}
	}
	if health := a.Health(); health.Pending != 0 || health.Failures != 3 || health.LastCode != "activity_conflict" || len(page.Events) != 2 {
		t.Fatalf("conflict stranded unrelated evidence: %+v %+v", health, page)
	}
}
