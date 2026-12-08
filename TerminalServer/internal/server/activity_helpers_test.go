package server

import (
	"context"
	"encoding/json"
	"testing"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
)

func activityFixture(t *testing.T) (*activity.Log, *storage.Store, hostapi.Identity) {
	t.Helper()
	store, _ := storageFixture(t)
	identity := hostapi.Identity{ServerID: "owner", Epoch: "epoch"}
	return activity.New(store, identity), store, identity
}

func activityEvent(id, status string) activity.Event {
	return activity.Event{ID: id, OperationID: id, Category: "git", EventType: "git.operation", Severity: "info", Status: status, Metadata: map[string]any{"operation": "fetch"}}
}

func activityRead(t *testing.T, a *activity.Log, method, payload string) any {
	t.Helper()
	result, code := a.Execute(context.Background(), method, json.RawMessage(payload))
	if code != "" {
		t.Fatal(code)
	}
	return result
}
