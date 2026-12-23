package server

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"ibudo-remote/sshclient"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/trace"
)

type budgetEvent struct {
	code              string
	requests, pending int
}

// Spends a real helper client's 4096-request budget with cheap failing reads.
func budgetFixture(t *testing.T) (*sshFilesystem, *[]budgetEvent, *int) {
	t.Helper()
	catalogRoot := "../../../Ibudo/remote-helpers"
	catalog, err := sshclient.LoadCatalog(catalogRoot)
	if err != nil {
		t.Fatal(err)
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
	home := t.TempDir()
	starts := 0
	start := func() (*sshclient.Client, error) {
		starts++
		cmd := exec.Command(executable, "serve", "--stdio", "--transport", "filesystem")
		cmd.Env = []string{"HOME=" + home, "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LANG=en_US.UTF-8"}
		process, err := startSSHHelperCommand(ctx, cmd)
		if err != nil {
			return nil, err
		}
		return sshclient.Connect(ctx, process, sshclient.Filesystem, artifact)
	}
	first, err := start()
	if err != nil {
		t.Fatal(err)
	}
	files := newSSHFilesystem(first, start)
	t.Cleanup(files.Close)
	events := &[]budgetEvent{}
	files.traceBudget = func(code string, requests, pending int) {
		*events = append(*events, budgetEvent{code, requests, pending})
	}
	payload, _ := json.Marshal(map[string]any{"method": "fs.read", "root": "/", "path": filepath.Join(home, "missing"), "offset": 0, "max_bytes": 1, "encoding": "base64"})
	reqCtx, reqCancel := context.WithTimeout(ctx, 60*time.Second)
	defer reqCancel()
	for i := 0; i < 4096; i++ {
		if _, err := files.Request(reqCtx, sshclient.FilesystemChannel, payload); err != nil {
			t.Fatal(i, err)
		}
	}
	if len(*events) != 0 {
		t.Fatalf("event before the budget was spent: %v", *events)
	}
	return files, events, &starts
}

func TestSSHFilesystemBudgetRetirementIsReportedOnce(t *testing.T) {
	t.Parallel()
	files, events, starts := budgetFixture(t)
	payload, _ := json.Marshal(map[string]any{"method": "fs.read", "root": "/", "path": "/nonexistent", "offset": 0, "max_bytes": 1, "encoding": "base64"})
	if _, err := files.Request(context.Background(), sshclient.FilesystemChannel, payload); err != nil {
		t.Fatal(err)
	}
	if *starts != 2 || len(*events) != 1 || (*events)[0] != (budgetEvent{"retired", 4096, 0}) {
		t.Fatalf("starts=%d events=%v", *starts, *events)
	}
}

// The first of these retires a spent, idle client, which closes it at once while others already
// hold it.
func TestSSHFilesystemBudgetRetirementKeepsConcurrentRequests(t *testing.T) {
	t.Parallel()
	files, _, _ := budgetFixture(t)
	payload, _ := json.Marshal(map[string]any{"method": "fs.read", "root": "/", "path": "/nonexistent", "offset": 0, "max_bytes": 1, "encoding": "base64"})
	begin := make(chan struct{})
	results := make(chan error, 32)
	for range cap(results) {
		go func() {
			<-begin
			_, err := files.Request(context.Background(), sshclient.FilesystemChannel, payload)
			results <- err
		}()
	}
	close(begin)
	for range cap(results) {
		if err := <-results; err != nil {
			t.Error(err)
		}
	}
}

func TestSSHFilesystemBudgetGivesUpWhileRetiredClientsDrain(t *testing.T) {
	t.Parallel()
	files, events, _ := budgetFixture(t)
	draining := []*sshclient.Client{{}, {}}
	files.mu.Lock()
	for _, client := range draining {
		files.retired[client] = true
	}
	files.mu.Unlock()
	defer func() { // Close would call Close on these unconnected stand-ins.
		files.mu.Lock()
		clear(files.retired)
		files.mu.Unlock()
	}()
	for range 2 { // every refusal fails, but only the first one is traced
		_, err := files.Request(context.Background(), sshclient.FilesystemChannel, []byte(`{}`))
		if !errors.Is(err, sshclient.ErrRequestBudget) || len(*events) != 1 || (*events)[0] != (budgetEvent{"gave_up", 4096, 0}) {
			t.Fatalf("err=%v events=%v", err, *events)
		}
	}
}

func TestSSHFilesystemBudgetTraceRecord(t *testing.T) {
	t.Parallel()
	tr := trace.New(t.TempDir(), hostapi.Identity{})
	s := &server{host: &hostServices{trace: tr}}
	generation, err := hostapi.NewUUID()
	if err != nil {
		t.Fatal(err)
	}
	s.traceSSHFilesystemBudget(generation, "retired", 4096, 3)
	s.traceSSHFilesystemBudget("not-a-uuid", "retired", 1, 1)
	data, err := os.ReadFile(tr.Path())
	if err != nil {
		t.Fatal(err)
	}
	var record trace.Record
	if err := json.Unmarshal([]byte(strings.TrimSpace(string(data))), &record); err != nil {
		t.Fatalf("expected exactly one record: %s", data)
	}
	if record.Name != "ssh.filesystem.budget" || record.Code != "retired" ||
		record.Metadata["connection_generation"] != generation || record.Metadata["requests"] != float64(4096) || record.Metadata["pending"] != float64(3) {
		t.Fatalf("unexpected record: %s", data)
	}
	t.Log(strings.TrimSpace(string(data)))
}
