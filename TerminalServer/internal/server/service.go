package server

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/vt"
)

// buildID identifies the sources this binary was built from. scripts/build-terminal-server.sh
// sets it; it is empty in development builds, which never call a running server outdated.
var buildID string

var errStorageUpgradeRequired = errors.New("storage_upgrade_required: restart the local server from Ibudo to upgrade storage")

var errIncompatible = errors.New("incompatible local server; restart it to use this version of Ibudo")

// greet returns the hello of whatever server answers on path, compatible or not.
func greet(path string) (event, error) {
	response, conn, err := connectServer(path)
	if err == nil {
		conn.Close()
	}
	return response, err
}

func connectServer(path string) (event, *net.UnixConn, error) {
	conn, err := net.DialTimeout("unix", path, time.Second)
	if err != nil {
		return event{}, nil, err
	}
	response, err := readServerHello(conn)
	if err != nil {
		conn.Close()
		return event{}, nil, err
	}
	return response, conn.(*net.UnixConn), nil
}

func readServerHello(conn net.Conn) (event, error) {
	conn.SetDeadline(time.Now().Add(time.Second))
	if err := json.NewEncoder(conn).Encode(request{Op: "hello"}); err != nil {
		return event{}, err
	}
	var response event
	if err := json.NewDecoder(conn).Decode(&response); err != nil {
		return event{}, err
	}
	if response.Type != "hello" || response.ServerPID <= 1 {
		return event{}, fmt.Errorf("unexpected reply from local server")
	}
	return response, nil
}

// An answering but incompatible endpoint is never replaced unasked: it may own live terminals.
func probeServer(path string) (event, error) {
	response, err := greet(path)
	if err != nil {
		return event{}, err
	}
	if !serverCompatible(response) {
		return event{}, errIncompatible
	}
	return response, nil
}

func serverCompatible(hello event) bool {
	remote, ok := hostapi.PeerTerminalProtocol(hello.MinimumProtocolVersion, hello.ProtocolVersion)
	return ok && hostapi.TerminalProtocolMismatch(hostapi.LocalTerminalProtocol, remote) == "" && hello.ServerID != ""
}

// stopServer ends a running server, and with it every shell it owns.
func stopServer(pid int, deadline time.Time) error {
	if err := syscall.Kill(pid, syscall.SIGTERM); err != nil && !errors.Is(err, syscall.ESRCH) {
		return err
	}
	for !errors.Is(syscall.Kill(pid, 0), syscall.ESRCH) {
		if time.Now().After(deadline) {
			return fmt.Errorf("local server (pid %d) did not stop", pid)
		}
		time.Sleep(20 * time.Millisecond)
	}
	return nil
}

// fileIdentity names the file at path, so a file replaced at the same path reads as another one.
func fileIdentity(path string) string {
	info, err := os.Stat(path)
	if err != nil {
		return ""
	}
	stat, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		return ""
	}
	return fmt.Sprintf("%d:%d", stat.Dev, stat.Ino)
}

// launchedExecutable is the file this process started from, read at startup.
type launchedExecutable struct{ path, identity string }

func currentExecutable() launchedExecutable {
	path, err := os.Executable()
	if err != nil {
		return launchedExecutable{}
	}
	return launchedExecutable{path, fileIdentity(path)}
}

// Installing Ibudo replaces the running server's executable, and macOS may then refuse
// that process protected folders such as Documents, so it must be restarted.
func (e launchedExecutable) replaced() bool {
	return e.identity != "" && fileIdentity(e.path) != e.identity
}

func serverOutdated(hello event, build string) bool {
	return build != "" && (hello.Build != build || hello.Replaced)
}

func checkServerState(stateDir string) error {
	if stateDir == "" {
		return errors.New("--state-dir required")
	}
	emulator, err := vt.New(80, 24, -1)
	if err != nil {
		return err
	}
	emulator.Close()
	if _, err := os.ReadDir(stateDir); err != nil {
		return fmt.Errorf("read state directory: %w", err)
	}
	// The owner can quarantine malformed JSON at startup. Preflight only reads it.
	if _, _, err := readLedger(filepath.Join(stateDir, "terminals.json")); err != nil {
		return fmt.Errorf("read terminal ledger: %w", err)
	}
	// Host storage is not checked: startup tolerates unavailable storage.
	if _, _, err := hostapi.ReadIdentity(filepath.Join(stateDir, "installation-id")); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return nil
}

// serverBundle is the application bundle the server must launch from.
func serverBundle(executable string) (string, error) {
	// The server starts as an application of its own. The Dock's Force Quit signals every process
	// in the app's coalition, however a child detaches, and removes the launchd jobs the app
	// bootstrapped; an application opened through LaunchServices is neither.
	bundle := filepath.Dir(filepath.Dir(filepath.Dir(executable)))
	if filepath.Ext(bundle) != ".app" {
		return "", fmt.Errorf("the local server must run from its application bundle: %s", executable)
	}
	return bundle, nil
}

func runServerSelfCheck(executable, stateDir string, deadline time.Time) error {
	ctx, cancel := context.WithTimeout(context.Background(), min(3*time.Second, time.Until(deadline)))
	defer cancel()
	output, err := exec.CommandContext(ctx, executable, "--self-check", "--state-dir", stateDir).CombinedOutput()
	if ctx.Err() != nil {
		return errors.New("replacement server self-check timed out")
	}
	if err != nil {
		if reason := strings.TrimSpace(string(output)); reason != "" {
			return fmt.Errorf("replacement server self-check failed: %s", reason)
		}
		return fmt.Errorf("replacement server self-check failed: %w", err)
	}
	return nil
}

// ensureServer returns the ID of the server it found or started, and whether that
// server was built from other sources than this helper or its executable was replaced.
// A restart replaces outdated servers, incompatible servers, and servers from another app bundle.
func ensureServer(socketPath, stateDir, namespace string, restart, macStorage bool) (string, bool, error) {
	executable, executableErr := os.Executable()
	install := newServerInstall(stateDir, buildID, executable, selfSignature, verifyBundleSignature)
	return ensureInstalledServer(socketPath, stateDir, executable, executableErr, buildID, restart, macStorage, install,
		func(socketPath, stateDir string, deadline time.Time, bundle string) (string, bool, error) {
			return launchServer(socketPath, stateDir, namespace, deadline, macStorage, bundle)
		})
}

// ensureInstalledServer launches from install's copy when there is one, else from the embedded bundle.
func ensureInstalledServer(socketPath, stateDir, executable string, executableErr error, build string, restart, macStorage bool, install *serverInstall, launchBundle func(string, string, time.Time, string) (string, bool, error)) (string, bool, error) {
	// The installed bundle is found or made once per call, under the startup lock.
	var installed string
	prepare := func(deadline time.Time) (bundle, serverExecutable string, err error) {
		if executableErr != nil {
			return "", "", executableErr
		}
		if install == nil {
			bundle, err = serverBundle(executable)
			return bundle, executable, err
		}
		if installed == "" {
			if installed, err = install.install(deadline); err != nil {
				return "", "", err
			}
		}
		return installed, install.executableIn(installed), nil
	}
	options := ensureOptions{requireOwnedStorage: macStorage}
	if install != nil {
		options.installedExecutable = install.executablePath()
	}
	return ensureServerWithOptions(socketPath, stateDir, executable, build, restart, func(dir string, deadline time.Time) error {
		// A replacement that cannot launch must not stop the running owner.
		_, serverExecutable, err := prepare(deadline)
		if err != nil {
			return err
		}
		return runServerSelfCheck(serverExecutable, dir, deadline)
	}, func(socketPath, stateDir string, deadline time.Time) (string, bool, error) {
		bundle, _, err := prepare(deadline)
		if err != nil {
			return "", false, err
		}
		id, outdated, err := launchBundle(socketPath, stateDir, deadline, bundle)
		if err == nil && install != nil {
			install.cleanup()
		}
		return id, outdated, err
	}, options)
}

func ensureServerWith(socketPath, stateDir, executable string, restart bool, check func(string, time.Time) error, launch func(string, string, time.Time) (string, bool, error), requireOwnedStorage ...bool) (string, bool, error) {
	return ensureServerForBuild(socketPath, stateDir, executable, buildID, restart, check, launch, requireOwnedStorage...)
}

func ensureServerForBuild(socketPath, stateDir, executable, expectedBuild string, restart bool, check func(string, time.Time) error, launch func(string, string, time.Time) (string, bool, error), requireOwnedStorage ...bool) (string, bool, error) {
	return ensureServerWithOptions(socketPath, stateDir, executable, expectedBuild, restart, check, launch,
		ensureOptions{requireOwnedStorage: len(requireOwnedStorage) > 0 && requireOwnedStorage[0]})
}

type ensureOptions struct {
	requireOwnedStorage bool
	// installedExecutable is where a team-signed server must run from. Empty outside copy-out mode.
	installedExecutable string
}

// runsFromOtherFile reports whether the server's executable is not the expected one. A server
// whose executable cannot be read is not reported, but a missing expected file is a mismatch.
func runsFromOtherFile(running, expected string) bool {
	if running == "" {
		return false
	}
	want, err := filepath.EvalSymlinks(expected)
	if err != nil {
		return true
	}
	if resolved, err := filepath.EvalSymlinks(running); err == nil {
		running = resolved
	}
	return running != want
}

func ensureServerWithOptions(socketPath, stateDir, executable, expectedBuild string, restart bool, check func(string, time.Time) error, launch func(string, string, time.Time) (string, bool, error), options ensureOptions) (string, bool, error) {
	if !filepath.IsAbs(socketPath) || !filepath.IsAbs(stateDir) {
		return "", false, fmt.Errorf("absolute --socket and --state-dir required")
	}
	if err := os.MkdirAll(stateDir, 0700); err != nil {
		return "", false, err
	}
	lock, err := os.OpenFile(filepath.Join(stateDir, "startup.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return "", false, err
	}
	defer lock.Close()
	deadline := time.Now().Add(8 * time.Second)
	for {
		err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			break
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) || time.Now().After(deadline) {
			return "", false, fmt.Errorf("local server startup lock: %w", err)
		}
		time.Sleep(50 * time.Millisecond)
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)
	outdated := func(hello event) bool { return serverOutdated(hello, expectedBuild) }
	hello, conn, err := connectServer(socketPath)
	if err == nil {
		defer conn.Close()
		compatible := serverCompatible(hello)
		storageUpgradeRequired := options.requireOwnedStorage && !hello.ServerOwnedStorage
		peerPID := localPeerPID(conn)
		// A server that does not run from the installed copy is outdated, as is one built from other sources.
		wrongFile := options.installedExecutable != "" && peerPID == hello.ServerPID &&
			runsFromOtherFile(localProcessExecutable(peerPID), options.installedExecutable)
		if !restart {
			if storageUpgradeRequired {
				return "", false, errStorageUpgradeRequired
			}
			if !compatible {
				return "", false, errIncompatible
			}
			return hello.ServerID, outdated(hello) || wrongFile, nil
		}
		replacementNeeded := !compatible || storageUpgradeRequired || outdated(hello) || wrongFile
		if !replacementNeeded && peerPID == hello.ServerPID {
			currentBundle := ownerGUIForExecutable(executable)
			runningBundle := ownerGUIForExecutable(localProcessExecutable(peerPID))
			replacementNeeded = currentBundle != "" && runningBundle != "" && currentBundle != runningBundle
		}
		if !replacementNeeded {
			return hello.ServerID, false, nil
		}
		if err := check(stateDir, deadline); err != nil {
			return "", false, err
		}
		if localPeerPID(conn) != hello.ServerPID {
			return "", false, errors.New("refusing to restart: server PID does not match the local socket peer")
		}
		if err := stopServer(hello.ServerPID, deadline); err != nil {
			return "", false, err
		}
		hello, err = probeServer(socketPath)
	}
	if err == nil {
		return hello.ServerID, outdated(hello), nil
	}
	if !errors.Is(err, syscall.ENOENT) && !errors.Is(err, syscall.ECONNREFUSED) {
		return "", false, err
	}
	// Only a refused socket is stale. Timeouts and malformed responses are not evidence of absence.
	if errors.Is(err, syscall.ECONNREFUSED) {
		info, statErr := os.Lstat(socketPath)
		if statErr != nil {
			return "", false, statErr
		}
		if info.Mode()&os.ModeSocket == 0 {
			return "", false, fmt.Errorf("refusing to replace non-socket path: %s", socketPath)
		}
		if err = os.Remove(socketPath); err != nil && !errors.Is(err, os.ErrNotExist) {
			return "", false, err
		}
	}
	return launch(socketPath, stateDir, deadline)
}

func launchServer(socketPath, stateDir, namespace string, deadline time.Time, macStorage bool, bundle string) (string, bool, error) {
	// open appends to the log; creating it here keeps it private.
	logPath := filepath.Join(stateDir, "server.log")
	output, err := os.OpenFile(logPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600)
	if err != nil {
		return "", false, err
	}
	defer output.Close()
	// -W keeps open running for as long as the server does, which is how a failed start shows.
	args := []string{"-W", "-g", "-j", "-n", "--stdout", logPath, "--stderr", logPath, bundle,
		"--args", "--socket", socketPath, "--state-dir", stateDir, "--storage-namespace", namespace}
	if macStorage {
		args = append(args, "--mac-storage")
	}
	open := exec.Command("/usr/bin/open", args...)
	open.Stdout, open.Stderr = output, output
	if err = open.Start(); err != nil {
		return "", false, err
	}
	defer open.Process.Kill()
	exited := make(chan error, 1)
	go func() { exited <- open.Wait() }()
	for time.Now().Before(deadline) {
		if hello, err := probeServer(socketPath); err == nil {
			return hello.ServerID, false, os.WriteFile(filepath.Join(stateDir, "server.pid"), []byte(strconv.Itoa(hello.ServerPID)), 0600)
		}
		select {
		case <-exited:
			return "", false, fmt.Errorf("local server exited during startup; see server.log")
		case <-time.After(50 * time.Millisecond):
		}
	}
	// Do not kill a potentially healthy server merely because readiness timed out.
	return "", false, fmt.Errorf("local server startup timed out; see server.log")
}
