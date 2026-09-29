package main

import (
	"bytes"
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
	if result.HelperName != "ibudo-remote" || result.HelperVersion != "0.2.0" || result.ProtocolVersion != 1 || result.BuildDigest != hex.EncodeToString(digest[:]) {
		t.Fatalf("self-check=%+v", result)
	}
	for _, arguments := range [][]string{{}, {"self-check"}, {"self-check", "--format", "text"}, {"serve", "--stdio", "--transport", "other"}, {"serve", "--stdio", "--transport", "primary", "extra"}} {
		if err := exec.Command(binary, arguments...).Run(); err == nil {
			t.Fatalf("invalid arguments accepted: %v", arguments)
		}
	}
}

func TestInternalRenderReadsShellAndReporterOnlyFromStdin(t *testing.T) {
	binary := filepath.Join(t.TempDir(), "ibudo-remote")
	command := exec.Command("go", "build", "-trimpath", "-buildvcs=false", "-ldflags=-buildid=", "-o", binary, ".")
	command.Dir = "."
	if output, err := command.CombinedOutput(); err != nil {
		t.Fatalf("build: %v: %s", err, output)
	}
	reporter := "/home/private/ibudo-remote-" + string(bytes.Repeat([]byte{'a'}, 64))
	render := exec.Command(binary, "internal-render-shell-integration")
	render.Stdin = bytes.NewBuffer(append(append([]byte("bash\x00"), []byte(reporter)...), 0))
	output, err := render.Output()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(output, []byte(reporter)) || !bytes.Contains(output, []byte("unset IBUDO_REMOTE_CWD_CHANNEL")) {
		t.Fatalf("rendered=%q", output)
	}
	if err := exec.Command(binary, "internal-render-shell-integration", "bash", reporter).Run(); err == nil {
		t.Fatal("private values accepted in argv")
	}
}

func TestReporterFailureDoesNotEchoStdinValues(t *testing.T) {
	binary := filepath.Join(t.TempDir(), "ibudo-remote")
	command := exec.Command("go", "build", "-trimpath", "-buildvcs=false", "-ldflags=-buildid=", "-o", binary, ".")
	command.Dir = "."
	if output, err := command.CombinedOutput(); err != nil {
		t.Fatalf("build: %v: %s", err, output)
	}
	sentinel := "UNIQUE_PRIVATE_SENTINEL"
	report := exec.Command(binary, "internal-cwd-report")
	report.Stdin = bytes.NewBufferString(sentinel + "\x00bash\x00reporter\x000\x00/private/path\x00")
	output, err := report.CombinedOutput()
	if err == nil {
		t.Fatal("invalid channel accepted")
	}
	if bytes.Contains(output, []byte(sentinel)) || bytes.Contains(output, []byte("/private/path")) {
		t.Fatalf("private input disclosed: %q", output)
	}
}
