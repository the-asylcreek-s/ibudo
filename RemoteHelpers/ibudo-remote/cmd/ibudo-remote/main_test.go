package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"ibudo-remote/internal/server"
)

func TestExecutableSelfCheckIdentityDigestAndExactCLI(t *testing.T) {
	binary := filepath.Join(t.TempDir(), "ibudo-remote")
	command := exec.Command("go", "build", "-trimpath", "-buildvcs=false", "-ldflags=-buildid=", "-o", binary, ".")
	command.Dir = "."
	if output, err := command.CombinedOutput(); err != nil {
		t.Fatalf("build: %v: %s", err, output)
	}
	data, err := os.ReadFile(binary)
	if err != nil {
		t.Fatal(err)
	}
	digest := sha256.Sum256(data)
	output, err := exec.Command(binary, "self-check", "--format", "json").Output()
	if err != nil {
		t.Fatal(err)
	}
	var result server.SelfCheckResult
	if err := json.Unmarshal(output, &result); err != nil {
		t.Fatal(err)
	}
	if result.HelperName != "ibudo-remote" || result.HelperVersion != "0.1.0" || result.ProtocolVersion != 1 || result.BuildDigest != hex.EncodeToString(digest[:]) {
		t.Fatalf("self-check=%+v", result)
	}
	for _, arguments := range [][]string{{}, {"self-check"}, {"self-check", "--format", "text"}, {"serve", "--stdio", "--transport", "other"}, {"serve", "--stdio", "--transport", "primary", "extra"}} {
		if err := exec.Command(binary, arguments...).Run(); err == nil {
			t.Fatalf("invalid arguments accepted: %v", arguments)
		}
	}
}
