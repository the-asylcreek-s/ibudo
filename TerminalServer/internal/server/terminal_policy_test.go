package server

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

func TestTerminalPolicyOwnerPublication(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	h, err := newHostServices(dir, "first")
	if err != nil {
		t.Fatal(err)
	}
	peer := context.Background()
	owner := context.WithValue(peer, hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	request := hostapi.Request{Version: 1, ID: "publish", Identity: &h.identity, Method: "terminal.policy.set",
		Payload: json.RawMessage(`{"version":1,"whenLastPaneExits":"close_workspace_tab"}`)}
	path := filepath.Join(dir, "terminal-policy.json")
	if response := h.execute(peer, request); response.Error == nil || response.Error.Code != "local_owner_required" {
		t.Fatalf("forwarded publication response: %+v", response.Error)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatalf("forwarded peer created a policy file: %v", err)
	}
	if response := h.execute(owner, request); response.Error != nil {
		t.Fatal(response.Error)
	}
	initial, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	request.Payload = json.RawMessage(`{"version":1,"whenLastPaneExits":"invalid"}`)
	if response := h.execute(owner, request); response.Error == nil || response.Error.Code != "invalid_request" {
		t.Fatalf("invalid publication response: %+v", response.Error)
	}
	if contents, err := os.ReadFile(path); err != nil || string(contents) != string(initial) {
		t.Fatalf("invalid publication replaced the file: %v", err)
	}
	h, err = newHostServices(dir, "second")
	if err != nil {
		t.Fatal(err)
	}
	read := func(want string) {
		t.Helper()
		response := h.execute(peer, hostapi.Request{Version: 1, ID: "info", Method: "server.info"})
		var info struct {
			Methods           []string
			WhenLastPaneExits string
		}
		if response.Error != nil || json.Unmarshal(response.Result, &info) != nil ||
			info.WhenLastPaneExits != want || !slices.Contains(info.Methods, "terminal.policy.set") {
			t.Fatalf("unexpected server info: %s (%+v)", response.Result, response.Error)
		}
	}
	read("close_workspace_tab")
	request.Identity = &h.identity
	request.Payload = json.RawMessage(`{"version":1,"whenLastPaneExits":"new_terminal"}`)
	if response := h.execute(owner, request); response.Error != nil {
		t.Fatal(response.Error)
	}
	read("new_terminal")
	request.Payload = json.RawMessage(`{"version":1,"environment":{"POLICY_MARKER":"private"}}`)
	if response := h.execute(owner, request); response.Error != nil {
		t.Fatal(response.Error)
	}
	read("close_workspace_tab")
	response := h.execute(peer, hostapi.Request{Version: 1, ID: "info", Method: "server.info"})
	if strings.Contains(string(response.Result), "POLICY_MARKER") {
		t.Fatal("server.info exposed the configured environment")
	}
}

func TestTerminalPolicySetWakesPolicyWaiters(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	owner := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	set := func(ctx context.Context) hostapi.Response {
		return h.execute(ctx, hostapi.Request{Version: 1, ID: "publish", Identity: &h.identity, Method: "terminal.policy.set",
			Payload: json.RawMessage(`{"version":1,"whenLastPaneExits":"close_workspace_tab"}`)})
	}

	info := h.execute(context.Background(), hostapi.Request{Version: 1, ID: "info", Method: "server.info"})
	var advertised hostapi.Info
	if err := json.Unmarshal(info.Result, &advertised); err != nil ||
		!slices.Contains(advertised.ChangeDomains, string(hostapi.DomainTerminalPolicy)) {
		t.Fatalf("server.info did not advertise the terminalPolicy domain: %s (%v)", info.Result, err)
	}

	awaitWait, reply := startHostWait(t, h, `{"after":0,"domains":["terminalPolicy"]}`)
	awaitWait()
	if response := set(owner); response.Error != nil {
		t.Fatal(response.Error)
	}
	requireHostWaitRevision(t, <-reply, 1)

	// A refused forwarded-peer publication changes nothing, so a wait past the owner's revision stays parked.
	awaitWait, reply = startHostWait(t, h, `{"after":1,"domains":["terminalPolicy"]}`)
	awaitWait()
	if response := set(context.Background()); response.Error == nil || response.Error.Code != "local_owner_required" {
		t.Fatalf("forwarded publication response: %+v", response.Error)
	}
	select {
	case r := <-reply:
		t.Fatalf("a refused publication woke the wait: %+v", r)
	case <-time.After(50 * time.Millisecond):
	}
}

func TestTerminalPolicyPrograms(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	owner := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	set := func(policy string) *hostapi.Error {
		return h.execute(owner, hostapi.Request{Version: 1, ID: "publish", Identity: &h.identity, Method: "terminal.policy.set",
			Payload: json.RawMessage(policy)}).Error
	}
	advertised := func() string {
		info := h.execute(context.Background(), hostapi.Request{Version: 1, ID: "info", Method: "server.info"})
		var fields struct {
			Programs json.RawMessage `json:"programs"`
		}
		if err := json.Unmarshal(info.Result, &fields); err != nil {
			t.Fatal(err)
		}
		return string(fields.Programs)
	}
	const programs = `[{"id":"z","name":"Zed","command":"zed .","folder":"~/site","openIn":"split_down","closeOnQuit":true},` +
		`{"id":"a","name":"Agent","command":"codex","openIn":"tab","closeOnQuit":false},` +
		`{"id":"f","name":"Float","command":"top","openIn":"floating","closeOnQuit":true}]`

	if got := advertised(); got != "[]" {
		t.Fatalf("programs before a publication: %s", got)
	}
	if failure := set(`{"version":1,"programs":` + programs + `}`); failure != nil {
		t.Fatal(failure)
	}
	if got := advertised(); got != programs {
		t.Fatalf("programs = %s", got)
	}
	for name, program := range map[string]string{
		"blank id":           `{"id":" ","command":"x","openIn":"pane"}`,
		"blank command":      `{"id":"x","command":"  ","openIn":"pane"}`,
		"two lines":          `{"id":"x","command":"a\nb","openIn":"pane"}`,
		"unknown open place": `{"id":"x","command":"x","openIn":"window"}`,
	} {
		if failure := set(`{"version":1,"programs":[` + program + `]}`); failure == nil || failure.Code != "invalid_request" {
			t.Errorf("%s: %+v", name, failure)
		}
	}
	if failure := set(`{"version":1}`); failure != nil {
		t.Fatal(failure)
	}
	if got := advertised(); got != "[]" {
		t.Fatalf("programs after they were removed: %s", got)
	}
}

func TestTerminalPolicyNewPositions(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		payload string
		valid   bool
	}{
		{`{"version":1}`, true},
		{`{"version":1,"newPanePosition":"end","newTabPosition":"end"}`, true},
		{`{"version":1,"newPanePosition":"after_current","newTabPosition":"after_current"}`, true},
		{`{"version":1,"newPanePosition":"start"}`, false},
		{`{"version":1,"newTabPosition":"afterCurrent"}`, false},
	} {
		if _, err := decodeTerminalPolicy([]byte(tc.payload)); (err == nil) != tc.valid {
			t.Fatalf("%s: err = %v", tc.payload, err)
		}
	}
	policy, err := decodeTerminalPolicy([]byte(afterCurrentPolicy))
	if err != nil || policy.NewPanePosition != newPositionAfterCurrent || policy.NewTabPosition != newPositionAfterCurrent {
		t.Fatalf("policy = %+v, %v", policy, err)
	}
}

func TestHostDefaultsAppliesPublishedTerminalPolicy(t *testing.T) {
	dir := t.TempDir()
	h, err := newHostServices(dir, "epoch")
	if err != nil {
		t.Fatal(err)
	}
	s := &server{host: h, resourcesRoot: dir}
	zsh := filepath.Join(dir, "shell-integration", "zsh")
	if err := os.MkdirAll(zsh, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(zsh, ".zshenv"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", dir)
	t.Setenv("SHELL", "/bin/zsh")
	t.Setenv("ZDOTDIR", dir)
	t.Setenv("LC_ALL", "C")
	ctx := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	publish := func(payload string) {
		t.Helper()
		response := h.execute(ctx, hostapi.Request{Version: 1, ID: "set", Identity: &h.identity,
			Method: "terminal.policy.set", Payload: json.RawMessage(payload)})
		if response.Error != nil {
			t.Fatal(response.Error)
		}
	}
	launch := func() (string, []string, []string) {
		t.Helper()
		cmd, err := s.prepareTerminalLaunch(&request{HostDefaults: true})
		if err != nil {
			t.Fatal(err)
		}
		return cmd.Path, cmd.Args, cmd.Env
	}
	_, args, env := launch()
	if !slices.Equal(args, []string{"-zsh"}) || !slices.Contains(env, "ZDOTDIR="+zsh) {
		t.Fatal("unconfigured server did not use its existing login shell and integration")
	}

	publish(`{"version":1,"shell":"/bin/zsh","arguments":["-i"],"environment":{"POLICY_MARKER":"configured"},"locale":"en_US.UTF-8","shellIntegration":false}`)
	path, args, env := launch()
	if path != "/bin/zsh" || !slices.Equal(args, []string{"-zsh", "-i"}) {
		t.Fatalf("unexpected configured launch: %s %q", path, args)
	}
	for _, entry := range []string{"ZDOTDIR=" + dir, "POLICY_MARKER=configured", "LANG=en_US.UTF-8"} {
		if !slices.Contains(env, entry) {
			t.Errorf("configured launch is missing %q", entry)
		}
	}
	if slices.Contains(env, "LC_ALL=C") {
		t.Error("inherited LC_ALL overrides the configured locale")
	}

	publish(`{"version":1,"shell":"/bin/zsh","arguments":["-i"],"command":{"kind":"direct","arguments":["/bin/sh","-c","exit 0"]}}`)
	path, args, _ = launch()
	if path != "/bin/sh" || !slices.Equal(args, []string{"/bin/sh", "-c", "exit 0"}) {
		t.Fatalf("explicit command did not override shell and arguments: %s %q", path, args)
	}
}
