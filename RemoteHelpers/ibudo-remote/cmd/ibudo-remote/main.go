package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"runtime"

	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotecwd"
	"ibudo-remote/internal/server"
)

func main() {
	if err := run(os.Args[1:]); err != nil {
		if errors.Is(err, remotecwd.ErrCurrentRejected) {
			os.Exit(3)
		}
		if errors.Is(err, remotecwd.ErrReporterReplacementRequired) {
			os.Exit(4)
		}
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
}

func run(arguments []string) error {
	digest, err := executableDigest()
	if err != nil {
		return err
	}
	platform, err := protocol.NormalizePlatform(runtime.GOOS, runtime.GOARCH)
	if err != nil {
		return err
	}
	if len(arguments) == 3 && arguments[0] == "self-check" && arguments[1] == "--format" && arguments[2] == "json" {
		result, err := server.SelfCheck(runtime.GOOS, runtime.GOARCH, digest)
		if err != nil {
			return err
		}
		return json.NewEncoder(os.Stdout).Encode(result)
	}
	if len(arguments) == 4 && arguments[0] == "serve" && arguments[1] == "--stdio" && arguments[2] == "--transport" {
		return server.Serve(os.Stdout, os.Stdin, server.Options{Transport: protocol.Transport(arguments[3]), Platform: platform, BuildDigest: digest})
	}
	if len(arguments) == 1 && arguments[0] == "internal-render-shell-integration" {
		script, err := remotecwd.RenderFromStdin(os.Stdin)
		if err != nil {
			return errors.New("shell integration unavailable")
		}
		if _, err := io.Copy(os.Stdout, bytes.NewReader(script)); err != nil {
			return errors.New("shell integration unavailable")
		}
		return nil
	}
	if len(arguments) == 1 && arguments[0] == "internal-cwd-report" {
		home, err := remotecwd.UserHome()
		if err != nil {
			return errors.New("cwd report unavailable")
		}
		return remotecwd.ReportFromStdin(os.Stdin, home)
	}
	return errors.New("usage: ibudo-remote self-check --format json | ibudo-remote serve --stdio --transport primary|filesystem")
}

func executableDigest() (string, error) {
	path, err := os.Executable()
	if err != nil {
		return "", err
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	digest := sha256.Sum256(data)
	return hex.EncodeToString(digest[:]), nil
}
