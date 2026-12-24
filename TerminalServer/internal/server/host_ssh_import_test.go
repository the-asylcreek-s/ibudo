package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

// importHost returns a host whose home directory holds the given ~/.ssh/config.
func importHost(t *testing.T, config string) (*hostServices, string) {
	t.Helper()
	h := nativeSSHHost(t)
	h.homeForTesting = t.TempDir()
	path := filepath.Join(h.homeForTesting, ".ssh", "config")
	writeImportConfig(t, path, config)
	return h, path
}

func writeImportConfig(t *testing.T, path, config string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(config), 0600); err != nil {
		t.Fatal(err)
	}
}

func importExchange[T any](t *testing.T, h *hostServices, method string, payload []byte) (string, T) {
	t.Helper()
	id := sshExchangeStage(t, h, method, payload)
	if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: id}); reply.Error != nil {
		t.Fatal(reply.Error)
	}
	data, _ := sshExchangeResult(t, h, id)
	var result T
	if err := json.Unmarshal(data, &result); err != nil {
		t.Fatal(err)
	}
	return id, result
}

func importPreview(t *testing.T, h *hostServices) (string, sshprofile.ImportPreview) {
	t.Helper()
	return importExchange[sshprofile.ImportPreview](t, h, "ssh.import.preview", []byte(`{}`))
}

func importCommitPayload(t *testing.T, previewID string, aliases ...string) []byte {
	t.Helper()
	payload, err := json.Marshal(sshImportCommitRequest{PreviewID: previewID, Aliases: aliases})
	if err != nil {
		t.Fatal(err)
	}
	return payload
}

func importCode(t *testing.T, h *hostServices, previewID string, aliases ...string) string {
	t.Helper()
	operationID, _ := hostapi.NewUUID()
	_, code := h.executeSSHImport(context.Background(), "ssh.import.commit", importCommitPayload(t, previewID, aliases...), operationID)
	return code
}

func insertProfile(t *testing.T, h *hostServices, profile sshprofile.Profile) {
	t.Helper()
	err := h.storage.WithDatabase(context.Background(), func(db *sql.DB) error {
		tx, err := db.Begin()
		if err != nil {
			return err
		}
		defer tx.Rollback()
		if err = sshprofile.Write(context.Background(), tx, profile, true); err != nil {
			return err
		}
		return tx.Commit()
	})
	if err != nil {
		t.Fatal(err)
	}
}

func manualProfile(t *testing.T, address string) sshprofile.Profile {
	t.Helper()
	profile, err := (sshprofile.Draft{DisplayName: "manual " + address, Address: address}).Profile(nil)
	if err != nil {
		t.Fatal(err)
	}
	return profile
}

func TestSSHImportCommitUsesRetainedOwnerPreview(t *testing.T) {
	t.Parallel()
	h, path := importHost(t, "Host accepted\n  User owner\nHost other\n")
	previewID, preview := importPreview(t, h)
	want := []sshprofile.ImportAlias{{Alias: "accepted", SourceFile: path, Line: 1, User: "owner"}, {Alias: "other", SourceFile: path, Line: 3}}
	if !slices.Equal(preview.Aliases, want) || preview.RootFailure != "" {
		t.Fatalf("bad preview %+v", preview)
	}
	// Replacing the source after preview must not replace what the user reviewed.
	writeImportConfig(t, path, "Host replacement\n")
	commitID, result := importExchange[sshImportCommitResult](t, h, "ssh.import.commit", importCommitPayload(t, previewID, "accepted"))
	if len(result.Profiles) != 1 {
		t.Fatalf("%+v", result)
	}
	got := result.Profiles[0]
	if got.DisplayName != "accepted" || got.Address != "accepted" || got.Username != nil || got.AuthenticationMode != "agent_or_default" ||
		got.Provenance == nil || got.Provenance.SourceID != path || got.Provenance.HostSelector != "accepted" || got.Provenance.Declaration.StartLine != 1 {
		t.Fatalf("unexpected profile %+v", got)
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
	before, _ := sshExchangeResult(t, h, commitID)
	revision := h.currentRevision()
	if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: commitID}); reply.Error != nil {
		t.Fatal(reply.Error)
	}
	again, _ := sshExchangeResult(t, h, commitID)
	if string(before) != string(again) || h.currentRevision() != revision {
		t.Fatal("commit replayed")
	}
	// A new confirmation of the same preview points at the original receipt.
	_, retry := importExchange[sshImportCommitResult](t, h, "ssh.import.commit", importCommitPayload(t, previewID, "other"))
	if retry.ConfirmationOperationID != commitID || len(retry.Profiles) != 0 || h.currentRevision() != revision {
		t.Fatal("new receipt duplicated preview import")
	}
	// A fresh preview is required for another import, and it marks the imported alias.
	writeImportConfig(t, path, "Host accepted\nHost other\n")
	freshID, fresh := importPreview(t, h)
	if len(fresh.Aliases) != 2 || !fresh.Aliases[0].AlreadyImported || fresh.Aliases[1].AlreadyImported {
		t.Fatalf("re-import did not mark existing rows %+v", fresh)
	}
	if code := importCode(t, h, freshID, "accepted"); code != "invalid_request" {
		t.Fatal("already imported alias accepted", code)
	}
	if code := importCode(t, h, freshID, "other", "OTHER"); code != "invalid_request" {
		t.Fatal("duplicate alias accepted", code)
	}
	if code := importCode(t, h, freshID, "unknown"); code != "invalid_request" {
		t.Fatal("alias outside preview accepted", code)
	}
	if code := importCode(t, h, freshID); code != "invalid_request" {
		t.Fatal("empty selection accepted", code)
	}
	_, second := importExchange[sshImportCommitResult](t, h, "ssh.import.commit", importCommitPayload(t, freshID, "other"))
	if len(second.Profiles) != 1 || second.Profiles[0].Address != "other" {
		t.Fatalf("%+v", second)
	}
	h.sshExchanges.expire(freshID)
	if code := importCode(t, h, freshID, "other"); code != "missing_preview" {
		t.Fatal("expired preview committed", code)
	}
}

func TestSSHImportPreviewRejectsPathAndUnknownFields(t *testing.T) {
	t.Parallel()
	h, _ := importHost(t, "Host a\n")
	for _, payload := range []string{`{"path":"/etc/hosts"}`, `{"path":null}`, `{"x":1}`} {
		if _, code := h.executeSSHImport(context.Background(), "ssh.import.preview", json.RawMessage(payload), ""); code != "invalid_request" {
			t.Fatal(payload, code)
		}
	}
}

func TestSSHImportPreviewMarksExistingRowsByAddressAndSelector(t *testing.T) {
	t.Parallel()
	h, _ := importHost(t, "Host beta GAMMA delta\n")
	insertProfile(t, h, manualProfile(t, "Beta"))
	id, _ := hostapi.NewUUID()
	bySelector := sshprofile.ImportedProfile(sshprofile.ImportAlias{Alias: "gamma", SourceFile: "/other/config", Line: 1}, id, 0)
	bySelector.Address = "10.0.0.5"
	insertProfile(t, h, bySelector)
	previewID, preview := importPreview(t, h)
	flags := map[string]bool{}
	for _, alias := range preview.Aliases {
		flags[alias.Alias] = alias.AlreadyImported
	}
	if len(flags) != 3 || !flags["beta"] || !flags["GAMMA"] || flags["delta"] {
		t.Fatalf("%+v", preview.Aliases)
	}
	if code := importCode(t, h, previewID, "beta"); code != "invalid_request" {
		t.Fatal(code)
	}
	_, result := importExchange[sshImportCommitResult](t, h, "ssh.import.commit", importCommitPayload(t, previewID, "delta"))
	if len(result.Profiles) != 1 || result.Profiles[0].Address != "delta" {
		t.Fatalf("%+v", result)
	}
}

func TestSSHImportCommitSkipsAliasCreatedAfterPreview(t *testing.T) {
	t.Parallel()
	h, _ := importHost(t, "Host racy\nHost other\n")
	previewID, _ := importPreview(t, h)
	insertProfile(t, h, manualProfile(t, "RACY"))
	commitID, result := importExchange[sshImportCommitResult](t, h, "ssh.import.commit", importCommitPayload(t, previewID, "racy", "other"))
	if len(result.Profiles) != 1 || result.Profiles[0].Address != "other" {
		t.Fatalf("%+v", result)
	}
	for _, row := range activityRead(t, h.activity, "activity.history", `{"limit":100}`).(activity.Page).Events {
		if row.Metadata["operation_id"] == commitID && !strings.Contains(row.Summary, "(1 of 2 SSH profiles)") {
			t.Fatal("receipt counts the skipped alias", row.Summary)
		}
	}
	var count int
	if err := h.storage.WithReadDatabase(context.Background(), func(db *sql.DB) error {
		return db.QueryRow("SELECT count(*) FROM ssh_profiles WHERE lower(address) = 'racy'").Scan(&count)
	}); err != nil || count != 1 {
		t.Fatal("duplicate alias row", count, err)
	}
}

func TestSSHImportCommitRollsBackAllAliasesAndHonoursCancel(t *testing.T) {
	t.Parallel()
	db := nativeSSHDatabase(t)
	count := func() (n int) {
		if err := db.QueryRow("SELECT count(*) FROM ssh_profiles").Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}
	before := count()
	valid := sshprofile.ImportAlias{Alias: "candidate", SourceFile: "/home/x/.ssh/config", Line: 1}
	invalid := sshprofile.ImportAlias{Alias: "", SourceFile: valid.SourceFile, Line: 2}
	if _, err := writeImportedProfiles(context.Background(), db, []sshprofile.ImportAlias{valid, invalid}); err == nil {
		t.Fatal("invalid alias committed")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := writeImportedProfiles(ctx, db, []sshprofile.ImportAlias{valid}); err == nil {
		t.Fatal("cancelled import committed")
	}
	if count() != before {
		t.Fatal("failed import changed storage")
	}
}

func TestSSHImportConcurrentConfirmationsKeepOneReceiptEvenAfterItExpires(t *testing.T) {
	t.Parallel()
	h, _ := importHost(t, "Host once\n")
	previewID, _ := importPreview(t, h)
	payload := importCommitPayload(t, previewID, "once")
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
	revision := h.currentRevision()
	if winner == "" || revision == 0 {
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
	_, retry := importExchange[sshImportCommitResult](t, h, "ssh.import.commit", payload)
	if retry.ConfirmationOperationID != winner || h.currentRevision() != revision {
		t.Fatal("expired receipt allowed replay")
	}
}

func TestServerInfoListsSSHImportMethods(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	info := hostExchange(t, &server{host: h}, hostapi.Request{Version: 1, ID: "info", Method: "server.info"})
	var capabilities hostapi.Info
	if err := json.Unmarshal(info.Result, &capabilities); err != nil {
		t.Fatal(err)
	}
	for _, method := range []string{"ssh.import.preview", "ssh.import.commit"} {
		if !slices.Contains(capabilities.Methods, method) {
			t.Fatal("server.info does not list", method)
		}
	}
}

func nativeSSHDatabase(t *testing.T) *sql.DB {
	t.Helper()
	data, err := os.ReadFile(swiftNativeFixture("server.v12.sqlite"))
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
