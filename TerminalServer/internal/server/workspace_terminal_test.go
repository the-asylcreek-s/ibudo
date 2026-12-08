package server

import (
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"testing"

	"ibudo-terminal-server/internal/sshprofile"
)

func attachWorkspaceTerminal(t *testing.T, s *server, id, cwd string, overrides map[string]string) *wireClient {
	t.Helper()
	client := connectTest(t, s)
	frame := map[string]any{
		"op": "attach", "backend": "ghostty", "terminalID": id, "hostDefaults": true, "cwd": cwd,
		"paneIdentity": map[string]any{
			"workspaceID": "workspace", "workspaceTabID": "tab", "paneID": id, "paneIndex": 1,
		},
	}
	if overrides != nil {
		frame["environmentOverrides"] = overrides
	}
	if err := client.encoder.Encode(frame); err != nil {
		t.Fatal(err)
	}
	client.kind(t, "snapshot")
	return client
}

func ownerControlPolicy(t *testing.T) ([]byte, string) {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "ibudo-341-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	path := filepath.Join(dir, "c.sock")
	listener, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	policy, err := json.Marshal(map[string]any{
		"version": 1, "environment": map[string]string{"TEST_POLICY": "owner"}, "controlSocketPath": path,
	})
	if err != nil {
		t.Fatal(err)
	}
	return policy, path
}

func TestOwnerAndViewerFirstAttachUseTheSameStoredLaunchEnvironment(t *testing.T) {
	t.Parallel()
	s, home := hostToolFixture(t)
	policy, route := ownerControlPolicy(t)
	if err := saveTerminalPolicy(s.host.terminalPolicyPath, policy); err != nil {
		t.Fatal(err)
	}
	profile := `printf '\nLAUNCH:%s|%s|%s|%s|%s|%s|%s|%s|%s\n' "$TEST_POLICY" "$TEST_OVERRIDE" "$IBUDO_SOCKET_PATH" "$IBUDO_APP_BOOT_ID" "$IBUDO_WORKSPACE_ID" "$IBUDO_WORKSPACE_TAB_ID" "$IBUDO_PANE_ID" "$IBUDO_PANE_INDEX" "$PWD"`
	if err := os.WriteFile(filepath.Join(home, ".zprofile"), []byte(profile), 0600); err != nil {
		t.Fatal(err)
	}
	for _, first := range []string{"owner", "viewer"} {
		t.Run(first, func(t *testing.T) {
			id := first + "-first"
			client := attachWorkspaceTerminal(t, s, id, home, map[string]string{
				"TEST_OVERRIDE": "transient", "IBUDO_SOCKET_PATH": "/spoofed.sock", "IBUDO_PANE_ID": "spoofed",
			})
			client.send(t, request{Op: "input", Data: []byte("source ~/.zprofile\r")})
			client.output(t, fmt.Sprintf("LAUNCH:owner|transient|%s|%s|workspace|tab|%s|1|%s", route, s.id, id, home))
			second := attachWorkspaceTerminal(t, s, id, home, nil)
			second.kind(t, "status")
		})
	}
}

func TestBothViewsReadAndActOnNeovimInEitherShell(t *testing.T) {
	t.Parallel()
	testWorkspaceNeovimViews(t, true)
}

func TestShellCreatedWithoutOwnerGUIShowsNeovimWhenOwnerOpens(t *testing.T) {
	t.Parallel()
	testWorkspaceNeovimViews(t, false)
}

func testWorkspaceNeovimViews(t *testing.T, ownerPublished bool) {
	t.Helper()
	nvim, err := exec.LookPath("nvim")
	if err != nil {
		t.Skip("nvim is required")
	}
	s, home := hostToolFixture(t)
	publishOwner := func(t *testing.T) {
		t.Helper()
		policy, _ := ownerControlPolicy(t)
		if err := saveTerminalPolicy(s.host.terminalPolicyPath, policy); err != nil {
			t.Fatal(err)
		}
	}
	if ownerPublished {
		publishOwner(t)
	}
	file := filepath.Join(home, "fixture.txt")
	if err := os.WriteFile(file, []byte("fixture\n"), 0600); err != nil {
		t.Fatal(err)
	}
	for _, first := range []string{"viewer", "owner"} {
		if !ownerPublished && first == "owner" {
			break
		}
		t.Run(first, func(t *testing.T) {
			id := first + "-nvim"
			client := attachWorkspaceTerminal(t, s, id, home, nil)
			if !ownerPublished {
				client.send(t, request{Op: "input", Data: []byte("printf 'CONTROL:%s\\n' \"${IBUDO_SOCKET_PATH-unset}\"\r")})
				client.output(t, "CONTROL:unset")
			}
			drainToolTerminal(t, client)
			args := []string{nvim, "-u", "NONE", "-i", "NONE", "--cmd", "set runtimepath^=" +
				filepath.Join(s.resourcesRoot, "tool-integrations", "ibudo.nvim"), "-c", "lua require('ibudo').setup()", "--", file}
			line := ""
			for _, arg := range args {
				line += sshprofile.ShellQuote(arg) + " "
			}
			client.send(t, request{Op: "input", Data: []byte(line + "\r")})
			viewerRead, registration := toolRegistration(t, s, id, "nvim")
			if !ownerPublished {
				publishOwner(t)
			}
			owner := attachWorkspaceTerminal(t, s, id, home, nil)
			drainToolTerminal(t, owner)
			ownerRead, ownerRegistration := toolRegistration(t, s, id, "nvim")
			if ownerRead.Incarnation != viewerRead.Incarnation || ownerRegistration.RegistrationID != registration.RegistrationID {
				t.Fatal("views observed different Neovim instances")
			}
			action := toolAction("tool.nvim.open", registration)
			action.AbsoluteRemotePath = file
			for _, observation := range []hostToolObservation{viewerRead, ownerRead} {
				if reply := toolActionRequest(t, s, observation, action); reply.Error != nil {
					t.Fatalf("open from view failed: %+v", reply.Error)
				}
			}
			if ownerRead.ExpiresInMS <= 0 || viewerRead.ExpiresInMS <= 0 {
				t.Fatal("expected positive remaining registration lifetime")
			}
		})
	}
}

func TestWorkspaceTerminalUsesServerNamespaceWithoutOwnerSocket(t *testing.T) {
	s := &server{dir: filepath.Join(t.TempDir(), "Ibudo", "server"), namespace: "IbudoDebug"}
	t.Setenv("IBUDO_NAMESPACE", "Ibudo")
	for _, hostDefaults := range []bool{true, false} {
		cmd, err := s.prepareTerminalLaunch(&request{
			HostDefaults: hostDefaults, TerminalID: "pane",
			PaneIdentity: &workspacePaneIdentity{WorkspaceID: "workspace", WorkspaceTabID: "tab", PaneID: "pane"},
		})
		if err != nil {
			t.Fatal(err)
		}
		if !slices.Contains(cmd.Env, "IBUDO_NAMESPACE=IbudoDebug") {
			t.Errorf("hostDefaults=%t: expected the server namespace", hostDefaults)
		}
	}
}

func TestWorkspaceTerminalFallsBackFromUnreadableSearchableCWD(t *testing.T) {
	if os.Getuid() == 0 {
		t.Skip("root bypasses the directory permissions")
	}
	home := t.TempDir()
	t.Setenv("HOME", home)
	cwd := filepath.Join(home, "searchable")
	if err := os.Mkdir(cwd, 0100); err != nil {
		t.Fatal(err)
	}
	s := testServer(t)
	cmd, err := s.prepareTerminalLaunch(&request{HostDefaults: true, CWD: cwd})
	if err != nil {
		t.Fatal(err)
	}
	if cmd.Dir != home {
		t.Fatalf("launch cwd = %q, want server home %q", cmd.Dir, home)
	}
}
