package server

import (
	"context"
	"encoding/json"
	"os/exec"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"testing"

	"ibudo-remote/hosttools"
	"ibudo-remote/sshclient"
)

const (
	linkSSHConnectionID = "C0000000-0000-4000-8000-000000000001"
	linkSSHGeneration   = "A0000000-0000-4000-8000-000000000001"
)

// sshLinkHelper is a ready helper session: the real filesystem helper serving
// this machine's disk, so the fixture's tree is the "remote" tree. It skips when
// the helper catalog has no binary for this platform.
func sshLinkHelper(t *testing.T, cwd string) (*sshHelperSnapshot, *sshHelperSession) {
	t.Helper()
	const catalogRoot = "../../../Ibudo/remote-helpers"
	catalog, err := sshclient.LoadCatalog(catalogRoot)
	if err != nil {
		t.Skip(err)
	}
	artifact, err := catalog.Select(runtime.GOOS + "-" + runtime.GOARCH)
	if err != nil {
		t.Skip(err)
	}
	executable, err := filepath.Abs(filepath.Join(catalogRoot, artifact.Path))
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	process, err := startSSHHelperCommand(ctx, exec.Command(executable, "serve", "--stdio", "--transport", "filesystem"))
	if err != nil {
		t.Fatal(err)
	}
	client, err := sshclient.Connect(ctx, process, sshclient.Filesystem, artifact)
	if err != nil {
		t.Fatal(err)
	}
	files := newSSHFilesystem(client, nil)
	t.Cleanup(files.Close)
	helper := &sshHelperSnapshot{State: "ready", SessionID: "session-1"}
	if cwd != "" {
		helper.CWD = &sshclient.CWDEvent{Path: cwd}
	}
	return helper, &sshHelperSession{filesystem: files}
}

// sshLinkHost is a host whose SSH pane ssh1 (tab t2) is bound to a connection
// with a ready helper.
func sshLinkHost(t *testing.T, cwd string) (*hostServices, *sshConnection) {
	t.Helper()
	helper, session := sshLinkHelper(t, cwd)
	h := paneCreateHost(t, true)
	resource := sshConnectionResource{ConnectionID: linkSSHConnectionID, Generation: linkSSHGeneration, TerminalID: "ssh1-terminal"}
	encoded, _ := json.Marshal(resource)
	sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = replace(payload, '"sshTerminalContext":{', '"sshTerminalContext":{"serverResource":`+string(encoded)+`,') WHERE id = 'ssh1'`)
	connection := &sshConnection{
		snapshot: &sshConnectionSnapshot{Resource: resource, State: sshConnected, PaneID: "ssh1", Helper: helper},
		helper:   session,
	}
	h.owner.mu.Lock()
	if h.owner.sshConnections == nil {
		h.owner.sshConnections = map[string]*sshConnection{}
	}
	h.owner.sshConnections[linkSSHConnectionID] = connection
	h.owner.mu.Unlock()
	return h, connection
}

func (c *sshConnection) setHelper(owner *server, mutate func(*sshHelperSnapshot)) {
	owner.mu.Lock()
	defer owner.mu.Unlock()
	mutate(c.snapshot.Helper)
}

func remotePreviewOf(t *testing.T, h *hostServices, paneID string) (path, root, source string) {
	t.Helper()
	var payload struct {
		FilePreviewContext struct {
			Location struct {
				Remote struct {
					Path, RootPath, SourcePaneContentID string
				}
			}
		}
	}
	if err := json.Unmarshal([]byte(paneRowByID(t, h, paneID).Payload), &payload); err != nil {
		t.Fatal(err)
	}
	remote := payload.FilePreviewContext.Location.Remote
	return remote.Path, remote.RootPath, remote.SourcePaneContentID
}

func TestSessionLinkOpenSSH(t *testing.T) {
	t.Parallel()
	f := newLinkFixture(t)
	outsideReal := filepath.Join(f.outside, "real.txt")
	for _, tc := range []struct {
		name, text, helperCWD string // helperCWD "-" is none
		code, line            string
		path, root            string
		folder                string // the reply names a folder and nothing is written
	}{
		{name: "relative to the helper's directory", text: "sub/b.txt", path: filepath.Join(f.root, "sub/b.txt"), root: f.root},
		{name: "link inside the root is rewritten to its target", text: "inside", path: filepath.Join(f.root, "a.txt"), root: f.root},
		{name: "folder with a line", text: "folder:3", folder: filepath.Join(f.root, "folder")},
		{name: "nested folder with a trailing slash", text: "sub/deep/", folder: filepath.Join(f.root, "sub/deep")},
		{name: "the pane's folder itself", text: ".", folder: f.root},
		{name: "link to a folder elsewhere keeps its name", text: "linkdir", folder: filepath.Join(f.root, "linkdir")},
		{name: "folder outside the pane directory", text: f.outside, code: "link_folder_outside_root"},
		{name: "folder with no directory", text: filepath.Join(f.root, "folder"), helperCWD: "-", code: "link_folder_outside_root"},
		{name: "tilde", text: "~/a.txt", code: "link_unresolved"},
		{name: "relative path with no directory", text: "a.txt", helperCWD: "-", code: "link_unresolved"},
		{name: "absolute path with no directory is checked against /", text: filepath.Join(f.root, "a.txt"), helperCWD: "-",
			path: filepath.Join(f.root, "a.txt"), root: f.root},
		{name: "link with no directory", text: filepath.Join(f.root, "escaping"), helperCWD: "-", path: outsideReal, root: f.outside},
		{name: "missing with no directory", text: filepath.Join(f.root, "nope.txt"), helperCWD: "-", code: "link_not_found"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			helperCWD := f.root
			if tc.helperCWD == "-" {
				helperCWD = ""
			}
			h, _ := sshLinkHost(t, helperCWD)
			before, counter := sessionRead(t, h), h.sessionCounter
			if tc.folder != "" {
				assertLinkFolder(t, h, linkArguments("t2", "ssh1", tc.text), tc.folder)
				return
			}
			pinSessionIDs(t, h, "N1")
			reply, code := runCommand(h, "c1", "link.open", linkArguments("t2", "ssh1", tc.text))
			if code != tc.code {
				t.Fatalf("got %q, want %q", code, tc.code)
			}
			if code != "" {
				if !reflect.DeepEqual(sessionRead(t, h).Snapshot, before.Snapshot) || h.sessionCounter != counter {
					t.Fatal("a refusal wrote")
				}
				return
			}
			want := map[string]string{"paneID": "N1", "slotID": "s1", "outcome": "created"}
			if tc.line != "" {
				want["line"] = tc.line
			}
			if !reflect.DeepEqual(reply.Created, want) {
				t.Fatal(reply.Created)
			}
			if path, root, source := remotePreviewOf(t, h, "N1"); path != tc.path || root != tc.root || source != "ssh1" {
				t.Fatalf("preview at %q rooted at %q from %q, want %q rooted at %q", path, root, source, tc.path, tc.root)
			}
		})
	}
}

// setSSHToolFolder gives the connection's helper a current tmux pane in cwd.
func (c *sshConnection) setSSHToolFolder(cwd string) {
	registration := hosttools.Registration{IsCurrent: true, CWD: &cwd, Address: hosttools.Address{ToolKind: "tmux"}}
	c.helper.tools = &sshToolBridge{snapshot: &sshclient.ToolSnapshot{Registrations: []hosttools.Registration{registration}}}
}

func TestSessionLinkOpenSSHUsesTheToolFolder(t *testing.T) {
	t.Parallel()
	f := newLinkFixture(t)
	h, connection := sshLinkHost(t, f.root)
	connection.setSSHToolFolder(filepath.Join(f.root, "sub"))
	pinSessionIDs(t, h, "N1")
	if _, code := runCommand(h, "c1", "link.open", linkArguments("t2", "ssh1", "b.txt")); code != "" {
		t.Fatal(code)
	}
	if path, _, _ := remotePreviewOf(t, h, "N1"); path != filepath.Join(f.root, "sub/b.txt") {
		t.Fatalf("preview at %q", path)
	}
}

// A shell that reports nothing is in front: its kernel directory beats both the
// tool's folder and the reported one.
func TestSessionLinkOpenSSHPrefersTheFallbackDirectory(t *testing.T) {
	t.Parallel()
	f := newLinkFixture(t)
	h, connection := sshLinkHost(t, f.root)
	connection.setSSHToolFolder(f.outside)
	connection.setHelper(h.owner, func(helper *sshHelperSnapshot) { helper.FallbackCWD = filepath.Join(f.root, "sub") })
	pinSessionIDs(t, h, "N1")
	if _, code := runCommand(h, "c1", "link.open", linkArguments("t2", "ssh1", "b.txt")); code != "" {
		t.Fatal(code)
	}
	if path, _, _ := remotePreviewOf(t, h, "N1"); path != filepath.Join(f.root, "sub/b.txt") {
		t.Fatalf("preview at %q", path)
	}
}

func TestSessionLinkOpenSSHReusesAnExistingPreview(t *testing.T) {
	t.Parallel()
	f := newLinkFixture(t)
	h, _ := sshLinkHost(t, f.root)
	first, code := runCommand(h, "c1", "link.open", linkArguments("t2", "ssh1", "a.txt"))
	if code != "" || first.Created["outcome"] != "created" {
		t.Fatal(code, first)
	}
	counter, batches := h.sessionCounter, batchCount(t, h)
	// A link to the same file lands on the same preview.
	reused, code := runCommand(h, "c2", "link.open", linkArguments("t2", "ssh1", "inside:4"))
	if code != "" || reused.Created["outcome"] != "reused" || reused.Created["paneID"] != first.Created["paneID"] || reused.Created["line"] != "4" {
		t.Fatal(code, reused)
	}
	if h.sessionCounter != counter || batchCount(t, h) != batches {
		t.Fatal("a reused preview wrote")
	}
	// The pane now launches another host: its earlier preview is not that file.
	sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = replace(payload, 'owner.example', 'other.example') WHERE id = 'ssh1'`)
	if reply, code := runCommand(h, "c3", "link.open", linkArguments("t2", "ssh1", "a.txt")); code != "" || reply.Created["outcome"] != "created" {
		t.Fatal(code, reply)
	}
}

func TestSessionLinkOpenSSHHelperStates(t *testing.T) {
	f := newLinkFixture(t)
	t.Run("pane without a connection", func(t *testing.T) {
		h := paneCreateHost(t, true)
		assertLinkRefused(t, h, linkArguments("t2", "ssh1", "a.txt"), "helper_unavailable")
	})
	for _, tc := range []struct {
		name   string
		mutate func(*sshConnection, *server)
		code   string
	}{
		{"helper not ready", func(c *sshConnection, s *server) {
			c.setHelper(s, func(helper *sshHelperSnapshot) { helper.State = "bootstrapping" })
		}, "helper_unavailable"},
		{"connection not connected", func(c *sshConnection, s *server) {
			s.mu.Lock()
			c.snapshot.State = sshLost
			s.mu.Unlock()
		}, "helper_unavailable"},
		{"connection of another generation", func(c *sshConnection, s *server) {
			s.mu.Lock()
			c.snapshot.Resource.Generation = "A0000000-0000-4000-8000-000000000002"
			s.mu.Unlock()
		}, "stale_context"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h, connection := sshLinkHost(t, f.root)
			tc.mutate(connection, h.owner)
			assertLinkRefused(t, h, linkArguments("t2", "ssh1", "a.txt"), tc.code)
		})
	}

	for _, tc := range []struct {
		name   string
		mutate func(*sshConnection, *server)
	}{
		{"helper session replaced", func(c *sshConnection, s *server) {
			c.setHelper(s, func(helper *sshHelperSnapshot) { helper.SessionID = "session-2" })
		}},
		{"helper no longer ready", func(c *sshConnection, s *server) {
			c.setHelper(s, func(helper *sshHelperSnapshot) { helper.State = "bootstrapping" })
		}},
		{"connection replaced", func(c *sshConnection, s *server) {
			s.mu.Lock()
			delete(s.sshConnections, linkSSHConnectionID)
			s.mu.Unlock()
		}},
	} {
		t.Run(tc.name+" during the check", func(t *testing.T) {
			h, connection := sshLinkHost(t, f.root)
			wrapLinkPrepare(t, func(prepare sessionPrepareFunc) sessionPrepareFunc {
				return func(ctx context.Context, h *hostServices, arguments json.RawMessage) (json.RawMessage, error) {
					prepared, err := prepare(ctx, h, arguments)
					tc.mutate(connection, h.owner)
					return prepared, err
				}
			})
			assertLinkRefused(t, h, linkArguments("t2", "ssh1", "a.txt"), "stale_context")
		})
	}
	t.Run("pane bound to another connection during the check", func(t *testing.T) {
		h, _ := sshLinkHost(t, f.root)
		wrapLinkPrepare(t, func(prepare sessionPrepareFunc) sessionPrepareFunc {
			return func(ctx context.Context, h *hostServices, arguments json.RawMessage) (json.RawMessage, error) {
				prepared, err := prepare(ctx, h, arguments)
				sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = replace(payload, ?, ?) WHERE id = 'ssh1'`, linkSSHGeneration, strings.Replace(linkSSHGeneration, "A", "B", 1))
				return prepared, err
			}
		})
		counter := h.sessionCounter
		if _, code := runCommand(h, "c1", "link.open", linkArguments("t2", "ssh1", "a.txt")); code != "stale_context" || h.sessionCounter != counter {
			t.Fatal(code)
		}
	})
}
