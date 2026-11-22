package main

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"syscall"
	"testing"
	"time"
)

func TestOwnerActivityRecoversAfterSQLiteWriterTimeout(t *testing.T) {
	h := ownerActivityHost(t)
	c := &sshConnection{snapshot: &sshConnectionSnapshot{State: sshAccepted, Resource: sshConnectionResource{ConnectionID: "connection", Generation: "generation", OperationID: "workflow"}}}
	s := &server{host: h}
	s.recordSSHConnectionOwnerEvent(c)
	var app *sql.DB
	if err := h.storage.withDatabase(context.Background(), func(db *sql.DB) error {
		var path string
		var sequence int
		var name string
		if err := db.QueryRow("PRAGMA database_list").Scan(&sequence, &name, &path); err != nil {
			return err
		}
		var err error
		app, err = sql.Open("sqlite3", path)
		return err
	}); err != nil {
		t.Fatal(err)
	}
	defer app.Close()
	app.SetMaxOpenConns(1)
	if _, err := app.Exec("BEGIN IMMEDIATE"); err != nil {
		t.Fatal(err)
	}
	defer app.Exec("ROLLBACK")
	finished := make(chan struct{})
	go func() {
		defer close(finished)
		c.snapshot.State = sshConnected
		s.recordSSHConnectionOwnerEvent(c)
		s.recordSSHHelperOwnerEvent(c, sshHelperSnapshot{Generation: "helper", State: "ready"})
	}()
	// Hold a real competing writer beyond the owner's write deadline and SQLite
	// busy wait. Neither authoritative transition will be published a second time.
	select {
	case <-finished:
	case <-time.After(12 * time.Second):
		t.Fatal("owner event writes did not finish")
	}
	health := h.activity.health()
	t.Logf("contended writer health: %+v", health)
	if health.Failures < 2 || health.Pending != 2 || health.Dropped != 0 {
		t.Fatalf("transient writer timeout lost owner evidence: %+v", health)
	}
	if _, err := app.Exec("ROLLBACK"); err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(5 * time.Second)
	for h.activity.health().Pending != 0 && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	page := activityRead(t, h.activity, "activity.history", `{"limit":10}`).(hostActivityPage)
	counts := map[string]int{}
	for _, row := range page.Events {
		counts[row.EventType]++
		if row.Status != "succeeded" {
			t.Fatalf("stale accepted receipt: %+v", row)
		}
	}
	if h.activity.health().Pending != 0 || len(page.Events) != 2 || counts["ssh.connection.connected"] != 1 || counts["ssh.helper.ready"] != 1 {
		t.Fatalf("recovery did not drain exact final outcomes: health=%+v rows=%+v", h.activity.health(), page.Events)
	}
}

func TestActivityRetryBurstExhaustsAndNextWriteRecovers(t *testing.T) {
	a, binding := activityFixture(t)
	lock, err := os.OpenFile(binding.DatabasePath+".access-lock", os.O_RDWR, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer lock.Close()
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
		t.Fatal(err)
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Millisecond)
	defer cancel()
	if err := a.write(ctx, activityEvent("retained", "succeeded")); !errors.Is(err, context.DeadlineExceeded) {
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
	before := a.health()
	if before.Failures != 1+hostActivityRetryLimit || before.Pending != 1 || before.Dropped != 0 || before.LastCode != "timeout" {
		t.Fatal(before)
	}
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_UN); err != nil {
		t.Fatal(err)
	}
	if err := a.write(context.Background(), activityEvent("next", "succeeded")); err != nil {
		t.Fatal(err)
	}
	page := activityRead(t, a, "activity.history", `{"limit":10}`).(hostActivityPage)
	if after := a.health(); after.Pending != 0 || after.Failures != before.Failures || len(page.Events) != 2 {
		t.Fatalf("next owner write did not recover retained evidence: %+v %+v", after, page)
	}
}

func TestActivityConflictingPendingRowDoesNotStrandOtherEvidence(t *testing.T) {
	a, _ := activityFixture(t)
	ctx := context.Background()
	if err := a.write(ctx, activityEvent("foreign", "succeeded")); err != nil {
		t.Fatal(err)
	}
	if err := a.storage.withDatabase(ctx, func(db *sql.DB) error {
		_, err := db.Exec(`UPDATE activity_events SET metadata='{}' WHERE id='foreign'`)
		return err
	}); err != nil {
		t.Fatal(err)
	}
	storage := a.storage
	a.storage = newHostStorage(t.TempDir(), "owner")
	for _, event := range []hostActivityEvent{activityEvent("foreign", "succeeded"), activityEvent("other", "succeeded")} {
		if err := a.write(ctx, event); !errors.Is(err, errStorageBootstrapRequired) {
			t.Fatal(err)
		}
	}
	a.storage = storage
	if err := a.storageReady(ctx); err != nil {
		t.Fatal(err)
	}
	page := activityRead(t, a, "activity.history", `{"limit":10}`).(hostActivityPage)
	for _, row := range page.Events {
		if row.ID == "foreign" && len(row.Metadata) != 0 {
			t.Fatal("foreign ownership overwritten", row)
		}
	}
	if health := a.health(); health.Pending != 0 || health.Failures != 3 || health.LastCode != "activity_conflict" || len(page.Events) != 2 {
		t.Fatalf("conflict stranded unrelated evidence: %+v %+v", health, page)
	}
}
