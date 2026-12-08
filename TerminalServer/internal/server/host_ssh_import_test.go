package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"testing"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

func TestSSHImportCommitUsesRetainedOwnerPreviewAndRiskSelection(t *testing.T) {
	t.Parallel()
	h := nativeSSHHost(t)
	path := filepath.Join(t.TempDir(), "config")
	if err := os.WriteFile(path, []byte("Host accepted\n User owner\nHost warned\n ProxyCommand nc %h %p\n"), 0600); err != nil {
		t.Fatal(err)
	}
	payload, _ := json.Marshal(map[string]string{"path": path})
	id := sshExchangeStage(t, h, "ssh.import.preview", payload)
	if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: id}); reply.Error != nil {
		t.Fatal(reply.Error)
	}
	data, _ := sshExchangeResult(t, h, id)
	var preview sshprofile.ImportPreview
	if err := json.Unmarshal(data, &preview); err != nil {
		t.Fatal(err)
	}
	if len(preview.Outcomes) != 2 || preview.Outcomes[0].Accepted == nil || preview.Outcomes[1].Warned == nil {
		t.Fatal("bad preview")
	}
	accepted, warned := preview.Outcomes[0].Accepted.Value.Profile, preview.Outcomes[1].Warned.Value.Profile
	// Replacing the source after preview must not replace what the user reviewed.
	if err := os.WriteFile(path, []byte("Host replacement\n"), 0600); err != nil {
		t.Fatal(err)
	}
	request := sshImportCommitRequest{PreviewID: id, Selection: sshImportSelection{Accepted: []string{accepted.ID}, Warned: []string{warned.ID}}}
	payload, _ = json.Marshal(request)
	commitID := sshExchangeStage(t, h, "ssh.import.commit", payload)
	if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: commitID}); reply.Error != nil {
		t.Fatal(reply.Error)
	}
	data, _ = sshExchangeResult(t, h, commitID)
	var result sshImportCommitResult
	if err := json.Unmarshal(data, &result); err != nil {
		t.Fatal(err)
	}
	if len(result.Profiles) != 1 || result.Profiles[0].DisplayName != "accepted" || result.Profiles[0].ID == accepted.ID || !reflect.DeepEqual(result.Profiles[0].Provenance, accepted.Provenance) {
		t.Fatal("owner preview or selection changed")
	}
	page := activityRead(t, h.activity, "activity.history", `{"limit":100}`).(activity.Page)
	foundReceipt := false
	for _, row := range page.Events {
		if row.Metadata["operation_id"] == commitID {
			foundReceipt = true
			if row.Summary != "Import SSH profiles: accepted (1 SSH profile) · completed" || row.Metadata["source_name"] != path || row.Metadata["count"] != float64(1) {
				t.Fatal("import context not persisted", row)
			}
		}
	}
	if !foundReceipt {
		t.Fatal("missing import Activity receipt")
	}
	// A repeated operation submit returns the original import IDs.
	if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: commitID}); reply.Error != nil {
		t.Fatal(reply.Error)
	}
	again, _ := sshExchangeResult(t, h, commitID)
	if string(data) != string(again) || h.currentRevision() != 1 {
		t.Fatal("commit replayed")
	}
	request.Selection.Acknowledged = []string{warned.ID}
	payload, _ = json.Marshal(request)
	retryID := sshExchangeStage(t, h, "ssh.import.commit", payload)
	if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: retryID}); reply.Error != nil {
		t.Fatal(reply.Error)
	}
	retryData, _ := sshExchangeResult(t, h, retryID)
	var retry sshImportCommitResult
	if err := json.Unmarshal(retryData, &retry); err != nil {
		t.Fatal(err)
	}
	if retry.ConfirmationOperationID != commitID || len(retry.Profiles) != 0 || h.currentRevision() != 1 {
		t.Fatal("new receipt duplicated preview import")
	}
	// A fresh preview is required for an intentional second import.
	if err := os.WriteFile(path, []byte("Host accepted\n User owner\nHost warned\n ProxyCommand nc %h %p\n"), 0600); err != nil {
		t.Fatal(err)
	}
	previewPayload, _ := json.Marshal(map[string]string{"path": path})
	freshID := sshExchangeStage(t, h, "ssh.import.preview", previewPayload)
	if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: freshID}); reply.Error != nil {
		t.Fatal(reply.Error)
	}
	sshExchangeResult(t, h, freshID)
	request.PreviewID = freshID
	payload, _ = json.Marshal(request)
	secondID := sshExchangeStage(t, h, "ssh.import.commit", payload)
	if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: secondID}); reply.Error != nil {
		t.Fatal(reply.Error)
	}
	bothData, _ := sshExchangeResult(t, h, secondID)
	var second sshImportCommitResult
	if err := json.Unmarshal(bothData, &second); err != nil {
		t.Fatal(err)
	}
	both := second.Profiles
	if len(both) != 2 || both[0].CreatedAt != both[1].CreatedAt || both[0].CreatedAt != both[0].UpdatedAt || both[1].Options.ProxyCommand == nil {
		t.Fatal("risk acknowledgement or shared timestamp lost")
	}
	request.Selection.Accepted = append(request.Selection.Accepted, accepted.ID)
	payload, _ = json.Marshal(request)
	operationID, _ := hostapi.NewUUID()
	if _, code := h.executeSSHImport(context.Background(), "ssh.import.commit", payload, operationID); code != "invalid_request" {
		t.Fatal("duplicate selection accepted", code)
	}
	h.sshExchanges.expire(freshID)
	request.Selection.Accepted = []string{accepted.ID}
	payload, _ = json.Marshal(request)
	if _, code := h.executeSSHImport(context.Background(), "ssh.import.commit", payload, operationID); code != "missing_preview" {
		t.Fatal("expired preview committed", code)
	}

}
func TestSSHImportCommitRollsBackAllCandidatesAndRejectsCredentialInjection(t *testing.T) {
	t.Parallel()
	db := nativeSSHDatabase(t)
	var before, after int
	if err := db.QueryRow("SELECT count(*) FROM ssh_profiles").Scan(&before); err != nil {
		t.Fatal(err)
	}
	profile, err := (sshprofile.Draft{DisplayName: "candidate", Address: "host"}).Profile(nil)
	if err != nil {
		t.Fatal(err)
	}
	invalid := profile
	invalid.DisplayName = ""
	if _, err = commitSSHImport(context.Background(), db, []sshprofile.Profile{profile, invalid}); err == nil {
		t.Fatal("invalid candidate committed")
	}
	if err = db.QueryRow("SELECT count(*) FROM ssh_profiles").Scan(&after); err != nil || after != before {
		t.Fatal("partial import committed", before, after, err)
	}
	invalid = profile
	invalid.CredentialLinks = []sshprofile.CredentialLink{{Purpose: "login_password", CredentialID: sshprofile.CredentialID{RawValue: "11111111-2222-3333-4444-555555555555"}}}
	if _, err = commitSSHImport(context.Background(), db, []sshprofile.Profile{profile, invalid}); err == nil {
		t.Fatal("credential injected")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err = commitSSHImport(ctx, db, []sshprofile.Profile{profile}); err == nil {
		t.Fatal("cancelled import committed")
	}
	if err = db.QueryRow("SELECT count(*) FROM ssh_profiles").Scan(&after); err != nil || after != before {
		t.Fatal("failed import changed storage")
	}
}

func TestSSHImportConcurrentConfirmationsKeepOneReceiptEvenAfterItExpires(t *testing.T) {
	t.Parallel()
	h := nativeSSHHost(t)
	path := filepath.Join(t.TempDir(), "config")
	if err := os.WriteFile(path, []byte("Host once\n"), 0600); err != nil {
		t.Fatal(err)
	}
	payload, _ := json.Marshal(map[string]string{"path": path})
	previewID := sshExchangeStage(t, h, "ssh.import.preview", payload)
	if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: previewID}); reply.Error != nil {
		t.Fatal(reply.Error)
	}
	sshExchangeResult(t, h, previewID)
	payload, _ = json.Marshal(sshImportCommitRequest{PreviewID: previewID, Selection: sshImportSelection{Defaults: true}})
	ids := []string{sshExchangeStage(t, h, "ssh.import.commit", payload), sshExchangeStage(t, h, "ssh.import.commit", payload)}
	for _, id := range ids {
		if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: id}); reply.Error != nil {
			t.Fatal(reply.Error)
		}
	}
	winner := ""
	results := make([]sshImportCommitResult, 2)
	for i, id := range ids {
		data, _ := sshExchangeResult(t, h, id)
		if err := json.Unmarshal(data, &results[i]); err != nil {
			t.Fatal(err)
		}
		if len(results[i].Profiles) == 1 {
			if winner != "" {
				t.Fatal("both confirmations imported")
			}
			winner = id
		}
	}
	if winner == "" || h.currentRevision() != 1 {
		t.Fatal("missing single accepted confirmation")
	}
	for i, result := range results {
		if ids[i] != winner && (result.ConfirmationOperationID != winner || len(result.Profiles) != 0) {
			t.Fatal("duplicate did not identify original receipt")
		}
	}
	status := sshExchangeCall(t, h, "status", sshExchangeRequest{ID: previewID})
	var receipt sshExchangeReceipt
	if err := json.Unmarshal(status.Result, &receipt); err != nil || receipt.ConfirmationOperationID != winner {
		t.Fatal("preview lost original receipt", err)
	}
	h.sshExchanges.expire(winner)
	retryID := sshExchangeStage(t, h, "ssh.import.commit", payload)
	if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: retryID}); reply.Error != nil {
		t.Fatal(reply.Error)
	}
	data, _ := sshExchangeResult(t, h, retryID)
	var retry sshImportCommitResult
	if err := json.Unmarshal(data, &retry); err != nil {
		t.Fatal(err)
	}
	if retry.ConfirmationOperationID != winner || h.currentRevision() != 1 {
		t.Fatal("expired receipt allowed replay")
	}
}

func nativeSSHDatabase(t *testing.T) *sql.DB {
	t.Helper()
	path := os.Getenv("IBUDO_STORAGE_INTEROP_FIXTURE")
	if path == "" {
		t.Skip("requires native profile fixture")
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	copyPath := filepath.Join(t.TempDir(), "profiles.sqlite")
	if err = os.WriteFile(copyPath, data, 0600); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite3", "file:"+copyPath+"?mode=rw&_foreign_keys=on")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	return db
}
