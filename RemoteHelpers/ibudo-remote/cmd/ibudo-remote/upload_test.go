package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

func TestUploadCommandsAndSignalCleanup(t *testing.T) {
	binary := filepath.Join(t.TempDir(), "ibudo-remote")
	build := exec.Command("go", "build", "-o", binary, ".")
	if output, err := build.CombinedOutput(); err != nil {
		t.Fatal(err, string(output))
	}
	home := exec.Command(binary, "internal-upload-home")
	output, err := home.Output()
	if err != nil {
		t.Fatal(err)
	}
	var response struct {
		Home string `json:"home"`
	}
	if json.Unmarshal(output, &response) != nil || !filepath.IsAbs(response.Home) {
		t.Fatal(string(output))
	}
	for _, command := range []string{"internal-upload", "internal-upload-home"} {
		if exec.Command(binary, command, "extra").Run() == nil {
			t.Fatal("extra arguments accepted")
		}
	}
	dir := t.TempDir()
	command := exec.Command(binary, "internal-upload")
	stdin, _ := command.StdinPipe()
	stdout, _ := command.StdoutPipe()
	var stderr bytes.Buffer
	command.Stderr = &stderr
	if err := command.Start(); err != nil {
		t.Fatal(err)
	}
	defer command.Process.Kill()
	encoder := json.NewEncoder(stdin)
	encoder.Encode(map[string]any{"operationID": "12345678-1234-1234-1234-123456789abc", "destination": dir, "basename": "file", "expectedSize": 5, "collisionPolicy": "replace"})
	ready, err := bufio.NewReader(stdout).ReadBytes('\n')
	if err != nil || !bytes.Contains(ready, []byte(`"type":"ready"`)) {
		t.Fatal(string(ready), err)
	}
	if err := command.Process.Signal(syscall.SIGTERM); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- command.Wait() }()
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("cancelled command succeeded")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("signal did not stop upload")
	}
	stdin.Close()
	entries, err := os.ReadDir(dir)
	if err != nil || len(entries) != 0 {
		t.Fatal("signal left partial", entries, err, stderr.String())
	}
}
