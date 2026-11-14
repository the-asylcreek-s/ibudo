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

func Install(ctx context.Context, catalog *Catalog, run RunCommand) (*Installation, error) {
	var nonceBytes [16]byte
	if _, err := rand.Read(nonceBytes[:]); err != nil {
		return nil, err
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
		return nil, errors.New("helper probe failed")
	}
	fields := bytes.Split(output, []byte{0})
	if (len(fields) != 5 && len(fields) != 6) || len(fields[len(fields)-1]) != 0 || !utf8.Valid(fields[2]) || len(fields[2]) > 4096 || !bytes.HasPrefix(fields[2], []byte("/")) {
		return nil, errors.New("invalid helper probe")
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
		return nil, errors.New("unsupported helper platform")
	}
	a, err := catalog.Select(platform)
	if err != nil {
		return nil, err
	}
	compatible := bytes.Equal(fields[3], append(a.SelfCheck(), '\n'))
	ready := false
	if len(fields) == 6 {
		if string(fields[4]) != "0" && string(fields[4]) != "1" {
			return nil, errors.New("invalid integration readiness")
		}
		ready = string(fields[4]) == "1"
	}
	if !compatible {
		data, err := a.readBytes()
		if err != nil {
			return nil, err
		}
		candidate := "ibudo-upload-" + nonce
		cleanup := func() {
			cleanupCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			run(cleanupCtx, ScriptCommand("candidateRemoval", catalog.AppVersion, platform, candidate), nil)
		}
		output, err = run(ctx, ScriptCommand("upload", catalog.AppVersion, platform, candidate), data)
		if err != nil || len(output) != 0 {
			cleanup()
			return nil, errors.New("helper upload failed")
		}
		output, err = run(ctx, ScriptCommand("bootstrap", catalog.AppVersion, platform, candidate, string(a.SelfCheck())), nil)
		if err != nil || len(output) != 0 {
			cleanup()
			return nil, errors.New("helper verification failed")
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
func SessionCommand(locator string) string { return "exec /bin/" + ScriptCommand("session", locator) }
