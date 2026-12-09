package server

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/vt"
)

func loadAppearance(path string) (*vt.Appearance, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var value vt.Appearance
	if err := json.Unmarshal(data, &value); err != nil {
		return nil, err
	}
	if err := value.Validate(); err != nil {
		return nil, err
	}
	return &value, nil
}

const appearanceFixture = "../../testdata/appearance/appearance.json"

func appearanceServer(t *testing.T) *server {
	t.Helper()
	s := streamServer(t)
	s.host.terminalPolicyPath = filepath.Join(s.dir, "terminal-policy.json")
	return s
}

func policyPayload(t *testing.T, a *vt.Appearance) json.RawMessage {
	t.Helper()
	payload, err := json.Marshal(terminalPolicy{Version: 1, Appearance: a})
	if err != nil {
		t.Fatal(err)
	}
	return payload
}

func publishPolicy(s *server, owner bool, payload json.RawMessage) hostapi.Response {
	ctx := context.Background()
	if owner {
		ctx = context.WithValue(ctx, hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	}
	return s.host.execute(ctx, hostapi.Request{Version: 1, ID: "set", Identity: &s.host.identity,
		Method: "terminal.policy.set", Payload: payload})
}

func paletteOf(t *testing.T, term *terminal) vt.Palette {
	t.Helper()
	term.mu.Lock()
	defer term.mu.Unlock()
	return term.emu.Palette()
}

func TestPolicyAppearance(t *testing.T) {
	t.Parallel()
	s := appearanceServer(t)
	first, err := loadAppearance(appearanceFixture)
	if err != nil {
		t.Fatal(err)
	}
	payload := policyPayload(t, first)

	if response := publishPolicy(s, false, payload); response.Error == nil || response.Error.Code != "local_owner_required" {
		t.Fatalf("forwarded publication response: %+v", response.Error)
	}
	if s.appearance != nil {
		t.Fatal("forwarded publication changed the appearance")
	}

	if response := publishPolicy(s, true, payload); response.Error != nil {
		t.Fatal(response.Error)
	}
	saved, err := os.ReadFile(s.host.terminalPolicyPath)
	if err != nil {
		t.Fatal(err)
	}
	invalid := *first
	invalid.CursorStyle = "invalid"
	if response := publishPolicy(s, true, policyPayload(t, &invalid)); response.Error == nil || response.Error.Code != "invalid_request" {
		t.Fatalf("invalid appearance response: %+v", response.Error)
	}
	if contents, err := os.ReadFile(s.host.terminalPolicyPath); err != nil || string(contents) != string(saved) {
		t.Fatalf("invalid appearance replaced the policy: %v", err)
	}

	viewer := connectTest(t, s)
	// A quiet command, so no shell prompt output races the marker below.
	viewer.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "themed", Cols: 80, Rows: 24,
		Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/sleep", "60"}}})
	viewer.kind(t, "snapshot")
	term := s.terminals["themed"]
	if got := paletteOf(t, term)[1]; got != [3]byte{0xcc, 0x24, 0x1d} {
		t.Fatalf("new terminal palette[1] = %x, want the published colour", got)
	}

	second := *first
	second.Palette = map[string]string{"1": "#123456"}
	for key, value := range first.Palette {
		if key != "1" {
			second.Palette[key] = value
		}
	}
	if response := publishPolicy(s, true, policyPayload(t, &second)); response.Error != nil {
		t.Fatal(response.Error)
	}
	if got := paletteOf(t, term)[1]; got != [3]byte{0x12, 0x34, 0x56} {
		t.Fatalf("live terminal palette[1] = %x after republish", got)
	}
	// The next event the viewer sees is this marker, so no appearance output came first.
	term.mu.Lock()
	term.sequence++
	marker := term.event("output", []byte("marker"))
	for v := range term.viewers {
		v.send(marker)
	}
	term.mu.Unlock()
	if got := viewer.kind(t, "output"); string(got.Data) != "marker" {
		t.Fatalf("republish sent output to the viewer: %q", got.Data)
	}
	// A policy without an appearance keeps the current one.
	if response := publishPolicy(s, true, policyPayload(t, nil)); response.Error != nil {
		t.Fatal(response.Error)
	}
	if s.appearance == nil || paletteOf(t, term)[1] != [3]byte{0x12, 0x34, 0x56} {
		t.Fatal("a policy without appearance dropped the current one")
	}
}

// Programs ask the owner's emulator for colours; the answer is the owner's theme.
func TestPolicyAppearanceAnswersColourQueries(t *testing.T) {
	t.Parallel()
	s := appearanceServer(t)
	a, err := loadAppearance(appearanceFixture)
	if err != nil {
		t.Fatal(err)
	}
	if response := publishPolicy(s, true, policyPayload(t, a)); response.Error != nil {
		t.Fatal(response.Error)
	}
	viewer := connectTest(t, s)
	// cat's tty echoes the emulator's reply, which makes it observable as output.
	viewer.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "query", Cols: 80, Rows: 24,
		Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/cat"}}})
	viewer.kind(t, "snapshot")
	term := s.terminals["query"]
	term.mu.Lock()
	term.emu.Write([]byte("\x1b]11;?\x07"))
	term.mu.Unlock()
	// #1d2021 as 16-bit channels.
	viewer.output(t, "11;rgb:1d1d/2020/2121")
}

func TestStartupLoadsPublishedAppearance(t *testing.T) {
	t.Parallel()
	s := appearanceServer(t)
	a, err := loadAppearance(appearanceFixture)
	if err != nil {
		t.Fatal(err)
	}
	if err := saveTerminalPolicy(s.host.terminalPolicyPath, policyPayload(t, a)); err != nil {
		t.Fatal(err)
	}
	s.loadAppearanceAtStartup()
	viewer := connectTest(t, s)
	viewer.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "startup", Cols: 80, Rows: 24})
	viewer.kind(t, "snapshot")
	if got := paletteOf(t, s.terminals["startup"])[1]; got != [3]byte{0xcc, 0x24, 0x1d} {
		t.Fatalf("startup palette[1] = %x, want the persisted colour", got)
	}

	other := appearanceServer(t)
	if err := saveTerminalPolicy(other.host.terminalPolicyPath, []byte(`{"version":1,"appearance":{}}`)); err != nil {
		t.Fatal(err)
	}
	other.loadAppearanceAtStartup()
	if other.appearance != nil {
		t.Fatal("invalid persisted appearance was applied")
	}
}

// Theme is app state: a viewer cannot recolour the shared emulator.
func TestViewerAppearanceCannotRecolour(t *testing.T) {
	t.Parallel()
	s := appearanceServer(t)
	a, err := loadAppearance(appearanceFixture)
	if err != nil {
		t.Fatal(err)
	}
	viewer := connectTest(t, s)
	attach := fmt.Sprintf(`{"op":"attach","backend":"ghostty","terminalID":"viewer","cols":80,"rows":24,"appearance":%s}`, policyAppearanceJSON(t, a))
	if _, err := viewer.conn.Write([]byte(attach + "\n")); err != nil {
		t.Fatal(err)
	}
	viewer.kind(t, "snapshot")
	term := s.terminals["viewer"]
	before := paletteOf(t, term)
	viewer.send(t, request{Op: "configure"})
	// The attach status may still be queued ahead of the reply.
	var reply event
	viewer.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	for reply.Type != "error" {
		if err := viewer.decoder.Decode(&reply); err != nil {
			t.Fatal(err)
		}
	}
	if !strings.Contains(reply.Message, "unknown operation") {
		t.Fatalf("configure reply: %+v", reply)
	}
	if paletteOf(t, term) != before {
		t.Fatal("a viewer changed the shared palette")
	}
	if before[1] == [3]byte{0xcc, 0x24, 0x1d} {
		t.Fatal("attach appearance reached the emulator")
	}
}

func policyAppearanceJSON(t *testing.T, a *vt.Appearance) string {
	t.Helper()
	data, err := json.Marshal(a)
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}
