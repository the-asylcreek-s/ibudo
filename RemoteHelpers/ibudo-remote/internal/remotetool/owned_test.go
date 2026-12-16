package remotetool

import (
	"bytes"
	"context"
	"ibudo-remote/nvimrpc"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"
)

func TestOwnedEntryNeverExpiresAndObservationStaysPositive(t *testing.T) {
	s, r := fixture(t)
	now := time.Now()
	s.now = func() time.Time { return now }
	closed := 0
	reg, err := s.RegisterOwned(r, func() { closed++ })
	if err != nil {
		t.Fatal(err)
	}
	now = now.Add(10 * Lifetime)
	snapshot, until := s.Observation()
	if len(snapshot.Registrations) != 1 || snapshot.Registrations[0].RegistrationID != reg.RegistrationID {
		t.Fatalf("owned entry expired: %+v", snapshot)
	}
	if remaining := until.Sub(now); remaining <= 0 || remaining > Lifetime {
		t.Fatalf("observation window %v, want within (0, %v]", remaining, Lifetime)
	}
	if closed != 0 {
		t.Fatal("closeFn ran early")
	}
	if len(s.Current().Registrations) != 1 {
		t.Fatal("Current dropped the owned entry")
	}
}

func TestOwnedAndPluginEntriesMixInObservation(t *testing.T) {
	s, r := fixture(t)
	now := time.Now()
	s.now = func() time.Time { return now }
	if _, err := s.RegisterOwned(r, nil); err != nil {
		t.Fatal(err)
	}
	plugin := r
	plugin.Address.ToolInstanceID = "plugin"
	plugin.ProcessID = 2 // another Neovim; the owned entry's own server would refuse a plugin entry
	if _, err := s.Apply(plugin); err != nil {
		t.Fatal(err)
	}
	now = now.Add(Lifetime - time.Second)
	if _, until := s.Observation(); until.Sub(now) != time.Second {
		t.Fatalf("until %v: the plugin entry's expiry should bound the window", until.Sub(now))
	}
	now = now.Add(time.Second)
	snapshot, _ := s.Observation()
	if len(snapshot.Registrations) != 1 || snapshot.Registrations[0].Address.ToolInstanceID != r.Address.ToolInstanceID {
		t.Fatalf("only the owned entry should remain: %+v", snapshot)
	}
}

func TestOwnedLifecycle(t *testing.T) {
	s, r := fixture(t)
	closed := 0
	reg, err := s.RegisterOwned(r, func() { closed++ })
	if err != nil {
		t.Fatal(err)
	}
	cwd := "/elsewhere"
	if err := s.UpdateOwned(reg.RegistrationID, Request{CWD: &cwd, Buffers: []string{"/elsewhere/a.txt"}}); err != nil {
		t.Fatal(err)
	}
	got := s.Current().Registrations[0]
	if *got.CWD != cwd || len(got.Buffers) != 1 || got.RegistrationID != reg.RegistrationID {
		t.Fatalf("update not applied: %+v", got)
	}
	if err := s.UpdateOwned(reg.RegistrationID, Request{Buffers: []string{"relative"}}); err == nil {
		t.Fatal("accepted an invalid buffer")
	}

	// Re-registering the same instance replaces the entry and closes the old one.
	next := r
	next.Address.ToolGeneration = 2
	replacement, err := s.RegisterOwned(next, nil)
	if err != nil || closed != 1 {
		t.Fatalf("replace: %v, closed %d", err, closed)
	}
	if err := s.UpdateOwned(reg.RegistrationID, Request{}); err == nil {
		t.Fatal("updated a replaced entry")
	}
	closedReplacement := false
	s.mu.Lock()
	s.entries[replacement.RegistrationID].closeFn = func() { closedReplacement = true }
	s.mu.Unlock()
	s.Unregister(replacement.RegistrationID)
	if !closedReplacement || len(s.Current().Registrations) != 0 {
		t.Fatal("Unregister did not remove and close the entry")
	}
	s.Unregister(replacement.RegistrationID) // idempotent
}

func TestUnregisterLeavesPluginEntries(t *testing.T) {
	s, r := fixture(t)
	v, err := s.Apply(r)
	if err != nil {
		t.Fatal(err)
	}
	s.Unregister(v.(Registration).RegistrationID)
	if len(s.Current().Registrations) != 1 {
		t.Fatal("Unregister removed a plugin entry")
	}
	if err := s.UpdateOwned(v.(Registration).RegistrationID, Request{}); err == nil {
		t.Fatal("UpdateOwned touched a plugin entry")
	}
}

func TestCloseRunsOwnedCloseFuncs(t *testing.T) {
	s, r := fixture(t)
	closed := 0
	if _, err := s.RegisterOwned(r, func() { closed++ }); err != nil {
		t.Fatal(err)
	}
	s.Close()
	s.Close()
	if closed != 1 {
		t.Fatalf("closeFn ran %d times", closed)
	}
}

func TestRegisterOwnedRejectsWrongSession(t *testing.T) {
	s, r := fixture(t)
	r.Address.PaneContentID = "other"
	if _, err := s.RegisterOwned(r, nil); err == nil {
		t.Fatal("accepted another session's address")
	}
}

func TestOpenOnOwnedEntryThroughFakeServer(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "ibd-736-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	socket := filepath.Join(dir, "s")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	requests := make(chan []byte, 4)
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go serveFake(conn, requests)
		}
	}()

	s, r := fixture(t)
	r.RPCPath, r.ProcessID = socket, os.Getpid()
	reg, err := s.RegisterOwned(r, nil)
	if err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(dir, "a b.txt")
	action := Request{Method: "tool.nvim.open", Address: reg.Address, RegistrationID: reg.RegistrationID, RegistrationGeneration: reg.RegistrationGeneration, CapabilityID: reg.CapabilityID, AbsoluteRemotePath: file, OpenMode: "vertical_split"}
	if err := s.Action(action); err != nil {
		t.Fatal(err)
	}
	got := <-requests
	for _, want := range []string{"nvim_exec_lua", openLua, file, "vertical_split"} {
		if !bytes.Contains(got, []byte(want)) {
			t.Fatalf("request lacks %q: %q", want, got)
		}
	}
	// A socket owned by another pid is refused rather than trusted.
	s.mu.Lock()
	s.entries[reg.RegistrationID].processID = os.Getpid() + 1
	s.mu.Unlock()
	if err := s.Action(action); err == nil || err.Error() != "tool_action_failed" {
		t.Fatalf("wrong pid: %v", err)
	}
}

// serveFake reads one request, reports its raw bytes and answers [1, 1, nil, true].
func serveFake(conn net.Conn, requests chan<- []byte) {
	defer conn.Close()
	var request []byte
	buffer := make([]byte, 4096)
	for !bytes.HasSuffix(request, []byte("vertical_split")) {
		_ = conn.SetReadDeadline(time.Now().Add(2 * time.Second))
		n, err := conn.Read(buffer)
		if err != nil {
			return
		}
		request = append(request, buffer[:n]...)
	}
	requests <- request
	_, _ = conn.Write([]byte{0x94, 1, 1, 0xc0, 0xc3})
}

func TestOwnedOpenAgainstRealNeovim(t *testing.T) {
	t.Parallel()
	nvim, err := exec.LookPath("nvim")
	if err != nil {
		t.Skip("nvim unavailable")
	}
	dir := socketTemp(t)
	for _, name := range []string{"home", "config", "data", "state", "cache", "tmp"} {
		if err := os.Mkdir(filepath.Join(dir, name), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	socket := filepath.Join(dir, "s")
	cmd := exec.Command(nvim, "--clean", "--headless", "--listen", socket)
	cmd.Env = append(os.Environ(), "HOME="+dir+"/home", "XDG_CONFIG_HOME="+dir+"/config", "XDG_DATA_HOME="+dir+"/data",
		"XDG_STATE_HOME="+dir+"/state", "XDG_CACHE_HOME="+dir+"/cache", "TMPDIR="+dir+"/tmp")
	stdin, _ := cmd.StdinPipe()
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { stdin.Close(); cmd.Process.Kill(); cmd.Wait() })
	waitSocket(t, socket)

	s, r := fixture(t)
	r.RPCPath, r.ProcessID = socket, cmd.Process.Pid
	reg, err := s.RegisterOwned(r, nil)
	if err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(dir, "opened.txt")
	if err := os.WriteFile(file, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	action := Request{Method: "tool.nvim.open", Address: reg.Address, RegistrationID: reg.RegistrationID, RegistrationGeneration: reg.RegistrationGeneration, CapabilityID: reg.CapabilityID, AbsoluteRemotePath: file}
	if err := s.Action(action); err != nil {
		t.Fatal(err)
	}
	client, err := nvimrpc.Dial(socket, cmd.Process.Pid, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	names, err := client.Call(ctx, "nvim_exec_lua", "return vim.tbl_map(vim.api.nvim_buf_get_name, vim.api.nvim_list_bufs())", []any{})
	if err != nil {
		t.Fatal(err)
	}
	resolved, err := filepath.EvalSymlinks(file) // Neovim reports /private/tmp for /tmp on macOS
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, name := range names.([]any) {
		found = found || name == resolved
	}
	if !found {
		t.Fatalf("buffers %v lack %s", names, file)
	}
	cmd.Process.Kill()
	select {
	case <-client.Done():
	case <-time.After(5 * time.Second):
		t.Fatal("Done not closed after nvim died")
	}
}
