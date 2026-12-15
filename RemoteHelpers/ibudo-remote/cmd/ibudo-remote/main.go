package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/signal"
	"runtime"
	"strconv"
	"syscall"
	"time"

	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotecwd"
	"ibudo-remote/internal/remotetool"
	"ibudo-remote/internal/server"
	"ibudo-remote/internal/toolintegration"
	"ibudo-remote/internal/upload"
)

func main() {
	if err := run(os.Args[1:]); err != nil {
		if errors.Is(err, remotecwd.ErrCurrentRejected) {
			os.Exit(3)
		}
		if errors.Is(err, remotetool.ErrNoRemoteRoute) {
			os.Exit(4)
		}
		if errors.Is(err, remotecwd.ErrReporterReplacementRequired) {
			os.Exit(4)
		}
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
}

func run(arguments []string) error {
	if len(arguments) == 1 && arguments[0] == "internal-upload" {
		// A pollable copy lets cancellation interrupt a blocked stdin read.
		fd, err := syscall.Dup(int(os.Stdin.Fd()))
		if err != nil {
			return errors.New("input_unavailable")
		}
		if err := syscall.SetNonblock(fd, true); err != nil {
			_ = syscall.Close(fd)
			return errors.New("input_unavailable")
		}
		input := os.NewFile(uintptr(fd), "upload-input")
		defer input.Close()
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM, syscall.SIGPIPE)
		defer stop()
		done := make(chan struct{})
		defer close(done)
		go func() {
			select {
			case <-ctx.Done():
				_ = input.Close()
			case <-done:
			}
		}()
		return upload.Run(ctx, input, os.Stdout)
	}
	if len(arguments) == 1 && arguments[0] == "internal-upload-home" {
		home, err := remotecwd.UserHome()
		if err != nil {
			return errors.New("home_unavailable")
		}
		return upload.Home(os.Stdout, home)
	}

	// Only these two report the build digest; hashing the multi-MB binary would otherwise slow
	// every shell hook that runs a subcommand.
	if len(arguments) == 3 && arguments[0] == "self-check" && arguments[1] == "--format" && arguments[2] == "json" {
		digest, err := executableDigest()
		if err != nil {
			return err
		}
		result, err := server.SelfCheck(runtime.GOOS, runtime.GOARCH, digest)
		if err != nil {
			return err
		}
		return json.NewEncoder(os.Stdout).Encode(result)
	}
	if len(arguments) == 4 && arguments[0] == "serve" && arguments[1] == "--stdio" && arguments[2] == "--transport" {
		digest, err := executableDigest()
		if err != nil {
			return err
		}
		platform, err := protocol.NormalizePlatform(runtime.GOOS, runtime.GOARCH)
		if err != nil {
			return err
		}
		return server.Serve(os.Stdout, os.Stdin, server.Options{Transport: protocol.Transport(arguments[3]), Platform: platform, BuildDigest: digest})
	}
	if len(arguments) == 1 && arguments[0] == "internal-install-tool-integrations" {
		home, err := remotecwd.UserHome()
		if err != nil {
			return errors.New("tool integrations unavailable")
		}
		result, err := toolintegration.Install(os.Stdin, home)
		if err != nil {
			return err
		}
		if _, err := fmt.Fprintln(os.Stdout, result); err != nil {
			return errors.New("tool integrations unavailable")
		}
		return nil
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
	if (len(arguments) == 2 || len(arguments) == 3) && arguments[0] == "internal-cwd-claim" {
		outputInfo, outputErr := os.Stdout.Stat()
		if outputErr != nil || outputInfo.Mode()&os.ModeCharDevice != 0 {
			return errors.New("shell session unavailable")
		}
		home, err := remotecwd.UserHome()
		if err != nil {
			return errors.New("shell session unavailable")
		}
		timeout := remotecwd.SessionClaimWait
		if len(arguments) == 3 {
			deadline, err := strconv.ParseInt(arguments[2], 10, 64)
			if err != nil {
				return errors.New("shell session unavailable")
			}
			timeout = time.Until(time.Unix(deadline, 0))
		}
		channel, err := remotecwd.ClaimWithWait(home, arguments[1], timeout)
		if err != nil {
			return err
		}
		_, err = fmt.Fprint(os.Stdout, channel)
		return err
	}
	if len(arguments) == 4 && arguments[0] == "internal-shell-anchor" {
		home, err := remotecwd.UserHome()
		if err != nil {
			return errors.New("shell anchor unavailable")
		}
		pid, err := strconv.Atoi(arguments[3])
		if err != nil {
			return errors.New("shell anchor unavailable")
		}
		deadline := time.Now().Add(remotecwd.SessionClaimWait)
		if value, err := strconv.ParseInt(arguments[2], 10, 64); err == nil {
			deadline = time.Unix(value, 0)
		}
		return remotecwd.RegisterAnchor(home, arguments[1], pid, deadline)
	}
	if len(arguments) == 2 && arguments[0] == "internal-foreground" {
		home, err := remotecwd.UserHome()
		if err != nil {
			return errors.New("foreground unavailable")
		}
		info, err := remotecwd.Foreground(home, arguments[1])
		if err != nil {
			return err
		}
		return json.NewEncoder(os.Stdout).Encode(remotecwd.NewForegroundProcess(info))
	}
	if len(arguments) == 1 && arguments[0] == "internal-cwd-report" {
		home, err := remotecwd.UserHome()
		if err != nil {
			return errors.New("cwd report unavailable")
		}
		return remotecwd.ReportFromStdin(os.Stdin, home)
	}
	if len(arguments) == 1 && (arguments[0] == "internal-tool-route" || arguments[0] == "internal-tool-route-mode") {
		home, err := remotecwd.UserHome()
		if err != nil {
			return err
		}
		dualSupported := arguments[0] == "internal-tool-route-mode"
		mode, err := remotetool.ProbeToolRoute(home, dualSupported)
		if !dualSupported {
			return err
		}
		if errors.Is(err, remotetool.ErrNoRemoteRoute) {
			mode = "none"
		} else if err != nil {
			mode = "unavailable"
		}
		_, err = fmt.Fprint(os.Stdout, mode)
		return err
	}
	if len(arguments) == 1 && arguments[0] == "internal-tool-report" {
		home, err := remotecwd.UserHome()
		if err != nil {
			return err
		}
		channel, err := remotetool.ChannelFromEnvironment(home)
		if err != nil {
			return err
		}
		return remotetool.Report(os.Stdin, os.Stdout, home, channel)
	}
	if len(arguments) == 1 && arguments[0] == "internal-tool-channel" {
		data, err := io.ReadAll(io.LimitReader(os.Stdin, remotecwd.MaximumChannelBytes+1))
		if err != nil {
			return err
		}
		value, err := remotetool.DeriveChannel(string(data))
		if err != nil {
			return err
		}
		_, err = fmt.Fprint(os.Stdout, value)
		return err
	}
	if len(arguments) == 3 && arguments[0] == "internal-publish-tool-route" {
		home, err := remotecwd.UserHome()
		if err != nil {
			return err
		}
		pid, err := strconv.Atoi(arguments[2])
		if err != nil {
			return err
		}
		return remotetool.PublishTTYRoute(home, os.Getenv("IBUDO_REMOTE_TOOL_CHANNEL"), arguments[1], pid)
	}
	if len(arguments) == 3 && arguments[0] == "internal-tmux-monitor" {
		home, err := remotecwd.UserHome()
		if err != nil {
			return err
		}
		return remotetool.MonitorTmux(home, arguments[1], arguments[2])
	}
	if len(arguments) == 1 && arguments[0] == "internal-tool-channel-file" {
		home, err := remotecwd.UserHome()
		if err != nil {
			return err
		}
		channel, err := remotetool.ChannelFromEnvironment(home)
		if err != nil {
			return err
		}
		file, err := remotetool.PublishChannelFile(home, channel)
		if err != nil {
			return err
		}
		_, err = fmt.Fprint(os.Stdout, file)
		return err
	}
	return errors.New("usage: ibudo-remote self-check --format json | ibudo-remote serve --stdio --transport primary|filesystem|git")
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
