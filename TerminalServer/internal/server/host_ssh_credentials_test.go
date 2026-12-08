package server

import (
	"bufio"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

const credentialA = "AAAAAAAA-1111-2222-3333-444444444444"
const credentialB = "BBBBBBBB-1111-2222-3333-444444444444"

func callCredential(t *testing.T, h *hostServices, identity hostapi.Identity, owner bool, method string, payload any, code string) hostapi.Response {
	t.Helper()
	wire, err := json.Marshal(payload)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: owner})
	reply := h.execute(ctx, hostapi.Request{Version: 1, ID: "credential-test", Identity: &identity, Method: "ssh.credentials." + method, Payload: wire})
	actual := ""
	if reply.Error != nil {
		actual = reply.Error.Code
	}
	if actual != code {
		t.Fatalf("%s code = %q, want %q", method, actual, code)
	}
	return reply
}

func TestSSHCredentialOwnerAuthorization(t *testing.T) {
	t.Parallel()
	identity := hostapi.Identity{ServerID: "owner", Epoch: "test"}
	h := &hostServices{identity: identity, changed: make(chan struct{})}
	for _, method := range []string{"profile", "references", "preflight", "create", "update", "unlink", "delete", "deleteInvalid",
		"advanceUpdatedAt", "pending.record", "pending.upperBound", "pending.page", "pending.prepare", "pending.complete", "pending.discard"} {
		t.Run(method, func(t *testing.T) {
			callCredential(t, h, identity, false, method, map[string]bool{"directOwnerGUI": true}, "local_owner_required")
			stale := identity
			stale.Epoch = "previous"
			callCredential(t, h, stale, true, method, struct{}{}, "stale_identity")
		})
	}
}

func TestSSHCredentialProfileTransactions(t *testing.T) {
	t.Parallel()
	h := nativeSSHHost(t)
	call := func(method string, request any) hostapi.Response {
		return callCredential(t, h, h.identity, true, method, request, "")
	}
	type mutation struct {
		Outcome     string
		Profile     *sshprofile.Profile
		CleanupWork struct{ CredentialIDs []sshprofile.CredentialID }
	}
	read := func(reply hostapi.Response) mutation {
		t.Helper()
		var value mutation
		if err := json.Unmarshal(reply.Result, &value); err != nil {
			t.Fatal(err)
		}
		return value
	}
	draft := map[string]any{"displayName": "Credential fixture", "address": "example.invalid"}
	link := func(id string) []map[string]any {
		return []map[string]any{{"purpose": "login_password", "credentialID": sshprofile.CredentialID{RawValue: id}}}
	}
	claim := func(id string) {
		call("pending.record", map[string]any{"credentialID": sshprofile.CredentialID{RawValue: id}})
	}
	invalid := read(call("create", map[string]any{"draft": draft, "links": link(credentialA)}))
	if invalid.Outcome != "unavailable" || h.currentRevision() != 0 {
		t.Fatalf("create without intent: %+v", invalid)
	}
	claim(credentialA)
	created := read(call("create", map[string]any{"draft": draft, "links": link(credentialA)}))
	if created.Outcome != "succeeded" || created.Profile == nil || len(created.Profile.CredentialLinks) != 1 {
		t.Fatalf("create result: %+v", created)
	}
	id := created.Profile.ID
	references := func() []struct {
		Purpose   string
		Reference struct {
			ID                   sshprofile.CredentialID
			CreatedAt, UpdatedAt float64
		}
	} {
		t.Helper()
		var value struct {
			References []struct {
				Purpose   string
				Reference struct {
					ID                   sshprofile.CredentialID
					CreatedAt, UpdatedAt float64
				}
			}
		}
		reply := call("references", map[string]any{"id": id})
		if err := json.Unmarshal(reply.Result, &value); err != nil || len(value.References) != 1 {
			t.Fatalf("references = %s (%v)", reply.Result, err)
		}
		return value.References
	}
	original := references()[0].Reference
	if original.ID.RawValue != credentialA || original.CreatedAt != original.UpdatedAt {
		t.Fatalf("initial metadata = %+v", original)
	}
	call("advanceUpdatedAt", map[string]any{"credentialID": sshprofile.CredentialID{RawValue: credentialA}})
	replaced := references()[0].Reference
	if replaced.CreatedAt != original.CreatedAt || replaced.UpdatedAt <= original.UpdatedAt {
		t.Fatalf("replacement metadata = %+v", replaced)
	}
	before := h.currentRevision()
	claim(credentialB)
	updated := read(call("update", map[string]any{"id": id, "expectedRevision": 1, "draft": draft, "links": link(credentialB)}))
	if updated.Outcome != "succeeded" || updated.Profile == nil || updated.Profile.Revision != 2 ||
		len(updated.CleanupWork.CredentialIDs) != 1 || updated.CleanupWork.CredentialIDs[0].RawValue != credentialA {
		t.Fatalf("update result: %+v", updated)
	}
	stale := read(call("update", map[string]any{"id": id, "expectedRevision": 1, "draft": draft, "links": link(credentialA)}))
	if stale.Outcome != "stale" || h.currentRevision() != before+1 {
		t.Fatalf("stale update: %+v", stale)
	}
	deleted := read(call("delete", map[string]any{"id": id, "expectedRevision": 2}))
	if deleted.Outcome != "succeeded" || len(deleted.CleanupWork.CredentialIDs) != 1 ||
		deleted.CleanupWork.CredentialIDs[0].RawValue != credentialB {
		t.Fatalf("delete result: %+v", deleted)
	}
}

func TestSSHCredentialPendingRepairAfterKeychainDeletion(t *testing.T) {
	t.Parallel()
	h := nativeSSHHost(t)
	request := map[string]any{"credentialID": sshprofile.CredentialID{RawValue: credentialA}}
	callCredential(t, h, h.identity, true, "pending.record", request, "")
	prepare := func() {
		t.Helper()
		reply := callCredential(t, h, h.identity, true, "pending.prepare", request, "")
		var value struct{ Disposition string }
		if err := json.Unmarshal(reply.Result, &value); err != nil || value.Disposition != "deleteItem" {
			t.Fatalf("prepare: %s (%v)", reply.Result, err)
		}
	}
	prepare()
	// Stop after the Keychain step and before acknowledging completion.
	restarted, err := newHostServices(filepath.Dir(h.storage.Path()), "restarted")
	if err != nil {
		t.Fatal(err)
	}
	h = restarted
	upperBound := callCredential(t, h, h.identity, true, "pending.upperBound", struct{}{}, "")
	var upper struct{ Cursor *json.RawMessage }
	if err := json.Unmarshal(upperBound.Result, &upper); err != nil || upper.Cursor == nil {
		t.Fatalf("lost pending work: %s (%v)", upperBound.Result, err)
	}
	page := callCredential(t, h, h.identity, true, "pending.page", map[string]any{"through": upper.Cursor}, "")
	var work struct {
		Work struct{ CredentialIDs []sshprofile.CredentialID }
	}
	if err := json.Unmarshal(page.Result, &work); err != nil || len(work.Work.CredentialIDs) != 1 ||
		work.Work.CredentialIDs[0].RawValue != credentialA {
		t.Fatalf("lost pending page: %s (%v)", page.Result, err)
	}
	prepare()
	callCredential(t, h, h.identity, true, "pending.complete", request, "")
	reply := callCredential(t, h, h.identity, true, "pending.upperBound", struct{}{}, "")
	if string(reply.Result) != `{"cursor":null}` {
		t.Fatalf("completed work survived: %s", reply.Result)
	}
}

// XCTest runs this test binary with an isolated socket and binds a Swift-migrated
// database. The regular server still authenticates the peer at the socket.
func TestSSHCredentialFixtureProcess(t *testing.T) {
	socket := os.Getenv("IBUDO_CREDENTIAL_FIXTURE_SOCKET")
	if socket == "" {
		t.Skip("only used by credential composition tests")
	}
	epoch, err := hostapi.NewUUID()
	if err != nil {
		t.Fatal(err)
	}
	state := os.Getenv("IBUDO_CREDENTIAL_FIXTURE_STATE")
	if state == "" {
		state = filepath.Dir(socket)
	}
	h, err := newHostServices(state, epoch, os.Getenv("IBUDO_CREDENTIAL_FIXTURE_MAC_STORAGE") == "1")
	if err != nil {
		t.Fatal(err)
	}
	// The app refuses a server that does not own its terminals.
	h.owner = &server{id: epoch, dir: state, host: h, terminals: make(map[string]*terminal)}
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	owner := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	for {
		conn, err := listener.Accept()
		if err != nil {
			t.Fatal(err)
		}
		// A changes.wait request must not block the owner's other connections.
		go func() {
			defer conn.Close()
			ctx, cancel := context.WithTimeout(owner, 30*time.Second)
			defer cancel()
			_ = conn.SetDeadline(time.Now().Add(30 * time.Second))
			scanner := bufio.NewScanner(conn)
			scanner.Buffer(make([]byte, 4096), hostapi.RequestLimit)
			if !scanner.Scan() {
				return
			}
			var envelope request
			if json.Unmarshal(scanner.Bytes(), &envelope) != nil || envelope.Op != "service" || envelope.Service == nil {
				return
			}
			go func() {
				scanner.Scan() // A client disconnect cancels its pending request.
				cancel()
			}()
			reply := struct {
				Type    string           `json:"type"`
				Service hostapi.Response `json:"service"`
			}{"service", h.execute(ctx, *envelope.Service)}
			if ctx.Err() == nil {
				_ = json.NewEncoder(conn).Encode(reply)
			}
		}()
	}
}

func TestSSHCredentialStagingRequiresOwnerForLargeProfile(t *testing.T) {
	t.Parallel()
	h := nativeSSHHost(t)
	payload, err := json.Marshal(map[string]any{"draft": map[string]any{
		"displayName": "Large credential profile", "address": "example.invalid",
		"identityFilePaths": slices.Repeat([]string{strings.Repeat("x", 4096)}, 18),
	}})
	if err != nil || len(payload) <= hostapi.RequestLimit {
		t.Fatalf("expected a draft beyond the direct request limit: %d (%v)", len(payload), err)
	}
	call := func(owner bool, op string, payload sshExchangeRequest, want string) hostapi.Response {
		t.Helper()
		wire, err := json.Marshal(payload)
		if err != nil {
			t.Fatal(err)
		}
		ctx := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: owner})
		reply := h.execute(ctx, hostapi.Request{Version: 1, ID: "credential-exchange", Identity: &h.identity, Method: "ssh.exchange." + op, Payload: wire})
		got := ""
		if reply.Error != nil {
			got = reply.Error.Code
		}
		if got != want {
			t.Fatalf("%s: got %q, want %q", op, got, want)
		}
		return reply
	}
	digest := sha256.Sum256(payload)
	begin := sshExchangeRequest{Method: "ssh.credentials.create", Size: len(payload), Digest: hex.EncodeToString(digest[:])}
	call(false, "begin", begin, "local_owner_required")
	started := call(true, "begin", begin, "")
	var receipt sshExchangeReceipt
	if err := json.Unmarshal(started.Result, &receipt); err != nil || receipt.ID == "" {
		t.Fatalf("begin = %s (%v)", started.Result, err)
	}
	ref := sshExchangeRequest{ID: receipt.ID}
	for _, op := range []string{"append", "submit", "status", "page", "release"} {
		call(false, op, ref, "local_owner_required")
	}
	for offset := 0; offset < len(payload); offset += sshExchangeChunk {
		call(true, "append", sshExchangeRequest{ID: receipt.ID, Offset: offset, Data: payload[offset:min(offset+sshExchangeChunk, len(payload))]}, "")
	}
	call(true, "submit", ref, "")
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		reply := call(true, "status", ref, "")
		if err := json.Unmarshal(reply.Result, &receipt); err != nil {
			t.Fatal(err)
		}
		if receipt.State == "completed" {
			if receipt.Error != "" || receipt.Size <= hostapi.RequestLimit || receipt.Revision != 1 {
				t.Fatalf("receipt = %+v", receipt)
			}
			call(false, "page", ref, "local_owner_required")
			call(true, "release", ref, "")
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("credential exchange did not complete")
}
