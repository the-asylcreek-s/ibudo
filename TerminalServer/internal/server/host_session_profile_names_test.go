package server

import (
	"context"
	"encoding/json"
	"fmt"
	"reflect"
	"strings"
	"testing"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

func TestProfileRenameUpdatesPaneNames(t *testing.T) {
	t.Parallel()
	h := sessionFixture(t)
	req := hostapi.Request{Version: hostapi.Version, ID: "profile", Identity: &h.identity, Method: "ssh.profiles.create"}
	req.Payload = json.RawMessage(`{"draft":{"displayName":"Old","address":"example.invalid"}}`)
	create := h.execute(context.Background(), req)
	var created sshprofile.MutationResult
	if create.Error != nil || json.Unmarshal(create.Result, &created) != nil || created.Profile == nil {
		t.Fatal("could not create test profile")
	}
	otherID, err := hostapi.NewUUID()
	if err != nil {
		t.Fatal(err)
	}
	snapshot := batchTestSnapshot()
	sshPayload := `{"generatedTitle":"ssh Old","sshTerminalContext":{"launchIdentity":{"kind":"profile","profileID":%q},"resolvedDisplayLabel":"Old","unknown":1.50},"titleOverride":"Keep","unknown": {"n": 2}}`
	previewPayload := `{"filePreviewContext":{"location":{"remote":{"launchIdentity":{"kind":"profile","profileID":%q},"sourceName":"Old","unknown":2.50},"unknown":[1, 2]},"unknown":true},"unknown":1}`
	snapshot.PaneTabs[0].Kind = "sshTerminal"
	snapshot.PaneTabs[0].Payload = fmt.Sprintf(sshPayload, created.Profile.ID)
	snapshot.PaneTabs[1].Kind = "filePreview"
	snapshot.PaneTabs[1].Payload = fmt.Sprintf(previewPayload, strings.ToLower(created.Profile.ID))
	snapshot.PaneTabs[2].Kind = "sshTerminal"
	snapshot.PaneTabs[2].Payload = fmt.Sprintf(sshPayload, otherID)
	seedSession(t, h, snapshot)
	seq := h.sessionCounter
	update := func(revision uint64, address string) {
		t.Helper()
		req.Method = "ssh.profiles.update"
		req.Payload, _ = json.Marshal(sshprofile.Mutation{ID: created.Profile.ID, ExpectedRevision: revision,
			Draft: &sshprofile.Draft{DisplayName: "New", Address: address}})
		res := h.execute(context.Background(), req)
		var mutation sshprofile.MutationResult
		if res.Error != nil || json.Unmarshal(res.Result, &mutation) != nil || mutation.Outcome != "succeeded" {
			t.Fatal("profile update failed")
		}
	}
	update(created.Profile.Revision, "example.invalid")
	batch := lastBatch(t, h, seq)
	stored := sessionRead(t, h).Snapshot.PaneTabs
	// The existing payload encoder normalizes outer field separators only.
	wantSSH := strings.Replace(snapshot.PaneTabs[0].Payload, `"resolvedDisplayLabel":"Old"`, `"resolvedDisplayLabel":"New"`, 1)
	wantSSH = strings.Replace(wantSSH, `"unknown": {`, `"unknown":{`, 1)
	wantPreview := strings.Replace(snapshot.PaneTabs[1].Payload, `"sourceName":"Old"`, `"sourceName":"New"`, 1)
	if stored[0].Payload != wantSSH || stored[1].Payload != wantPreview || !reflect.DeepEqual(stored[2], snapshot.PaneTabs[2]) {
		t.Fatal("rename should update only the matching label and source name")
	}
	if batch.Sequence != seq+1 || batchCount(t, h) != int(seq)+1 || !reflect.DeepEqual(batch.Upserts.PaneTabs, stored[:2]) {
		t.Fatal("rename should publish both changed panes together")
	}
	update(created.Profile.Revision+1, "other.example.invalid")
	if h.sessionCounter != batch.Sequence {
		t.Fatal("same name should not publish a session batch")
	}
}

// The profile editor saves through the credentials route.
func TestCredentialRouteRenameUpdatesPaneNames(t *testing.T) {
	t.Parallel()
	h := sessionFixture(t)
	req := hostapi.Request{Version: hostapi.Version, ID: "profile", Identity: &h.identity, Method: "ssh.profiles.create"}
	req.Payload = json.RawMessage(`{"draft":{"displayName":"Old","address":"example.invalid"}}`)
	create := h.execute(context.Background(), req)
	var created sshprofile.MutationResult
	if create.Error != nil || json.Unmarshal(create.Result, &created) != nil || created.Profile == nil {
		t.Fatal("could not create test profile")
	}
	snapshot := batchTestSnapshot()
	snapshot.PaneTabs[0].Kind = "sshTerminal"
	snapshot.PaneTabs[0].Payload = fmt.Sprintf(
		`{"sshTerminalContext":{"launchIdentity":{"kind":"profile","profileID":%q},"resolvedDisplayLabel":"Old"}}`,
		created.Profile.ID)
	seedSession(t, h, snapshot)
	req.Method = "ssh.credentials.update"
	req.Payload, _ = json.Marshal(sshCredentialProfileRequest{ID: created.Profile.ID,
		ExpectedRevision: created.Profile.Revision, Draft: &sshprofile.Draft{DisplayName: "New", Address: "example.invalid"}})
	owner := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	res := h.execute(owner, req)
	var mutation sshCredentialMutationResult
	if res.Error != nil || json.Unmarshal(res.Result, &mutation) != nil || mutation.Outcome != "succeeded" {
		t.Fatal("credential route update failed")
	}
	if got := sessionRead(t, h).Snapshot.PaneTabs[0].Payload; !strings.Contains(got, `"resolvedDisplayLabel":"New"`) {
		t.Fatalf("pane label not updated: %s", got)
	}
}
