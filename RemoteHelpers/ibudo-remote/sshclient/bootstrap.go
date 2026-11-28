package sshclient

import (
	"bytes"
	"context"
	"crypto/rand"
	"embed"
	"encoding/hex"
	"errors"
	"strings"
	"time"
	"unicode/utf8"
)

// These scripts preserve SSHRemoteHelperBootstrapCoordinator,
// SSHRemoteShellIntegrationBootstrap, SSHRemoteHelperProbe and SSHSessionLauncher.
// The helper's renderer remains the owner of the installed shell integration.
//
//go:embed scripts/*.sh
var scripts embed.FS

type RunCommand func(context.Context, string, []byte) ([]byte, error)

func Quote(value string) string { return "'" + strings.ReplaceAll(value, "'", "'\"'\"'") + "'" }
func ScriptCommand(name string, arguments ...string) string {
	script, err := scripts.ReadFile("scripts/" + name + ".sh")
	if err != nil {
		panic("unknown helper script")
	}
	words := []string{"sh", "-c", Quote(string(script)), "sh"}
	for _, arg := range arguments {
		words = append(words, Quote(arg))
	}
	return strings.Join(words, " ")
}

type Installation struct {
	Catalog          *Catalog
	Artifact         *Artifact
	Nonce            string
	IntegrationReady bool
}

type BootstrapError struct {
	Stage    string
	Code     string
	Duration time.Duration
}

func (e *BootstrapError) Error() string { return e.Stage + ": " + e.Code }

func bootstrapFailure(stage, code string, started time.Time) error {
	return &BootstrapError{Stage: stage, Code: code, Duration: time.Since(started)}
}

func commandFailureCode(err error) string {
	var status interface{ ExitCode() int }
	if errors.As(err, &status) && status.ExitCode() == 78 {
		return "incompatible_artifact"
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return "timeout"
	}
	if err != nil {
		return "command_failed"
	}
	return "invalid_output"
}

func Install(ctx context.Context, catalog *Catalog, run RunCommand) (*Installation, error) {
	started := time.Now()
	var nonceBytes [16]byte
	if _, err := rand.Read(nonceBytes[:]); err != nil {
		return nil, bootstrapFailure("probe", "nonce_failed", started)
	}
	nonce := hex.EncodeToString(nonceBytes[:])
	args := []string{catalog.AppVersion}
	for _, platform := range []string{"linux-amd64", "linux-arm64", "darwin-arm64"} {
		if a, err := catalog.Select(platform); err == nil {
			args = append(args, platform, a.SHA256, string(a.SelfCheck()))
		}
	}
	output, err := run(ctx, ScriptCommand("probe", args...), nil)
	if err != nil || len(output) > 64*1024 {
		return nil, bootstrapFailure("probe", commandFailureCode(err), started)
	}
	fields := bytes.Split(output, []byte{0})
	if (len(fields) != 5 && len(fields) != 6) || len(fields[len(fields)-1]) != 0 || !utf8.Valid(fields[2]) || len(fields[2]) > 4096 || !bytes.HasPrefix(fields[2], []byte("/")) {
		return nil, bootstrapFailure("probe", "invalid_output", started)
	}
	platform := ""
	switch string(fields[0]) + ":" + string(fields[1]) {
	case "Linux:x86_64", "Linux:amd64":
		platform = "linux-amd64"
	case "Linux:aarch64", "Linux:arm64":
		platform = "linux-arm64"
	case "Darwin:arm64":
		platform = "darwin-arm64"
	default:
		return nil, bootstrapFailure("probe", "incompatible_artifact", started)
	}
	a, err := catalog.Select(platform)
	if err != nil {
		return nil, bootstrapFailure("probe", "incompatible_artifact", started)
	}
	compatible := bytes.Equal(fields[3], append(a.SelfCheck(), '\n'))
	ready := false
	if len(fields) == 6 {
		if string(fields[4]) != "0" && string(fields[4]) != "1" {
			return nil, bootstrapFailure("probe", "invalid_output", started)
		}
		ready = string(fields[4]) == "1"
	}
	if !compatible {
		started = time.Now()
		data, err := a.readBytes()
		if err != nil {
			return nil, bootstrapFailure("upload", "incompatible_artifact", started)
		}
		candidate := "ibudo-upload-" + nonce
		cleanup := func() {
			cleanupCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			run(cleanupCtx, ScriptCommand("candidateRemoval", catalog.AppVersion, platform, candidate), nil)
		}
		output, err = run(ctx, ScriptCommand("upload", catalog.AppVersion, platform, candidate), data)
		if err != nil || len(output) != 0 {
			failure := bootstrapFailure("upload", commandFailureCode(err), started)
			cleanup()
			return nil, failure
		}
		started = time.Now()
		output, err = run(ctx, ScriptCommand("bootstrap", catalog.AppVersion, platform, candidate, string(a.SelfCheck())), nil)
		if err != nil || len(output) != 0 {
			failure := bootstrapFailure("self_check", commandFailureCode(err), started)
			cleanup()
			return nil, failure
		}
	}
	if !compatible || !ready {
		output, err = run(ctx, ScriptCommand("integration", catalog.AppVersion, platform, a.SHA256, string(a.SelfCheck()), nonce), nil)
		ready = err == nil && len(output) == 0
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	return &Installation{catalog, a, nonce, ready}, nil
}

func (i *Installation) TransportCommand(transport Transport) string {
	return ScriptCommand("transport", i.Catalog.AppVersion, i.Artifact.Platform, string(transport))
}
func (i *Installation) Cleanup(ctx context.Context, run RunCommand) {
	run(ctx, ScriptCommand("cleanup", i.Catalog.AppVersion, i.Artifact.Platform, i.Nonce), nil)
}

// SessionCommand waits for an ibudo.session that runs one of helperDigests;
// see SSHSessionLauncher for the stale-launcher grace period.
func SessionCommand(locator string, helperDigests ...string) string {
	return "exec /bin/" + ScriptCommand("session", append([]string{locator}, helperDigests...)...)
}
