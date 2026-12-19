package server

import (
	"context"
	"database/sql"
	"testing"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
)

func TestOwnerActivityRecoversAfterSQLiteWriterTimeout(t *testing.T) {
	t.Parallel()
	h := ownerActivityHost(t)
	h.storage.BusyTimeout = 300 * time.Millisecond
	h.activity.RetryBaseDelay = 10 * time.Millisecond
	h.activity.Committed = func() { h.invalidate(hostapi.DomainActivity) }
	c := &sshConnection{snapshot: &sshConnectionSnapshot{State: sshAccepted, Resource: sshConnectionResource{ConnectionID: "connection", Generation: "generation", OperationID: "workflow"}}}
	s := &server{host: h}
	s.recordSSHConnectionOwnerEvent(c)
	var app *sql.DB
	if err := h.storage.WithDatabase(context.Background(), func(db *sql.DB) error {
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
	health := h.activity.Health()
	t.Logf("contended writer health: %+v", health)
	if health.Failures < 2 || health.Pending != 2 || health.Dropped != 0 {
		t.Fatalf("transient writer timeout lost owner evidence: %+v", health)
	}
	if _, err := app.Exec("ROLLBACK"); err != nil {
		t.Fatal(err)
	}
	committed, _, _ := h.changeWaitState(0, nil)
	deadline := time.Now().Add(5 * time.Second)
	for h.activity.Health().Pending != 0 && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if _, _, relevant := h.changeWaitState(committed, []hostapi.Domain{hostapi.DomainActivity}); !relevant {
		t.Fatal("replayed pending events did not invalidate Activity")
	}
	page := activityRead(t, h.activity, "activity.history", `{"limit":10}`).(activity.Page)
	counts := map[string]int{}
	for _, row := range page.Events {
		counts[row.EventType]++
		if row.Status != "succeeded" {
			t.Fatalf("stale accepted receipt: %+v", row)
		}
	}
	if h.activity.Health().Pending != 0 || len(page.Events) != 2 || counts["ssh.connection.connected"] != 1 || counts["ssh.helper.ready"] != 1 {
		t.Fatalf("recovery did not drain exact final outcomes: health=%+v rows=%+v", h.activity.Health(), page.Events)
	}
}
