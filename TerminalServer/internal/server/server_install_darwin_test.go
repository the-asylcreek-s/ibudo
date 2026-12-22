package server

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"
)

// signedBundle builds and ad hoc signs a throwaway server bundle. Nothing here runs it.
func signedBundle(t *testing.T, parent string) (bundle, hash string) {
	t.Helper()
	bundle = filepath.Join(parent, "IbudoServer.app")
	files := map[string]string{
		"Contents/MacOS/IbudoServer": "#!/bin/sh\nexit 0\n",
		"Contents/Info.plist": `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>IbudoServer</string>
<key>CFBundleIdentifier</key><string>test.install.terminal-server</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
`,
		"Contents/Resources/data.txt": "resource",
	}
	for name, content := range files {
		path := filepath.Join(bundle, name)
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0755); err != nil {
			t.Fatal(err)
		}
	}
	if output, err := exec.Command("/usr/bin/codesign", "--force", "--sign", "-", bundle).CombinedOutput(); err != nil {
		t.Skipf("cannot sign a test bundle: %v: %s", err, output)
	}
	hash, err := bundleSignatureHash(bundle)
	if err != nil || hash == "" {
		t.Fatalf("hash of the signed bundle: %q, %v", hash, err)
	}
	return bundle, hash
}

func teamInstall(stateDir, bundle, hash string, verify func(string, string) error) *serverInstall {
	return newServerInstall(stateDir, "build", filepath.Join(bundle, "Contents/MacOS/IbudoServer"),
		func() (string, string, string, bool) { return "test.install.terminal-server", "TEAM", hash, true }, verify)
}

func soon() time.Time { return time.Now().Add(10 * time.Second) }

func TestVerifyBundleSignature(t *testing.T) {
	t.Parallel()
	tamper := func(t *testing.T, bundle, name string) {
		t.Helper()
		path := filepath.Join(bundle, name)
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, append(data, ' '), 0755); err != nil {
			t.Fatal(err)
		}
	}
	for _, c := range []struct {
		name   string
		mutate func(t *testing.T, bundle, hash string) (string, string)
		valid  bool
	}{
		{"valid", func(t *testing.T, bundle, hash string) (string, string) { return bundle, hash }, true},
		{"changed resource", func(t *testing.T, bundle, hash string) (string, string) {
			tamper(t, bundle, "Contents/Resources/data.txt")
			return bundle, hash
		}, false},
		{"changed Info.plist", func(t *testing.T, bundle, hash string) (string, string) {
			tamper(t, bundle, "Contents/Info.plist")
			return bundle, hash
		}, false},
		{"added file", func(t *testing.T, bundle, hash string) (string, string) {
			if err := os.WriteFile(filepath.Join(bundle, "Contents/Resources/extra.txt"), []byte("extra"), 0644); err != nil {
				t.Fatal(err)
			}
			return bundle, hash
		}, false},
		{"wrong hash", func(t *testing.T, bundle, hash string) (string, string) {
			return bundle, strings.Repeat("0", len(hash))
		}, false},
	} {
		t.Run(c.name, func(t *testing.T) {
			t.Parallel()
			bundle, hash := signedBundle(t, t.TempDir())
			bundle, hash = c.mutate(t, bundle, hash)
			if err := verifyBundleSignature(bundle, hash); (err == nil) != c.valid {
				t.Fatalf("valid=%v, err=%v", c.valid, err)
			}
		})
	}
	t.Run("symlinked bundle", func(t *testing.T) {
		t.Parallel()
		dir := t.TempDir()
		bundle, hash := signedBundle(t, filepath.Join(dir, "real"))
		install := teamInstall(filepath.Join(dir, "state"), bundle, hash, verifyBundleSignature)
		if err := os.MkdirAll(filepath.Join(install.root, hash), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(bundle, install.bundlePath()); err != nil {
			t.Fatal(err)
		}
		if err := install.check(install.bundlePath()); err == nil || !strings.Contains(err.Error(), "symbolic link") {
			t.Fatalf("err=%v", err)
		}
	})
}

func hasEntries(t *testing.T, pattern string) []string {
	t.Helper()
	matches, err := filepath.Glob(pattern)
	if err != nil {
		t.Fatal(err)
	}
	return matches
}

func TestServerInstallLifecycle(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	source, hash := signedBundle(t, filepath.Join(dir, "app"))
	install := teamInstall(filepath.Join(dir, "Ibudo", "server"), source, hash, verifyBundleSignature)
	if want := filepath.Join(dir, "Ibudo", "server-versions"); install.root != want {
		t.Fatalf("root = %s", install.root)
	}

	installed, err := install.install(soon())
	if err != nil || installed != filepath.Join(install.root, hash, "IbudoServer.app") {
		t.Fatalf("first install: %q, %v", installed, err)
	}
	if info, err := os.Stat(install.root); err != nil || info.Mode().Perm() != 0700 {
		t.Fatalf("root: %v, %v", info, err)
	}
	if err := verifyBundleSignature(installed, hash); err != nil {
		t.Fatal(err)
	}
	if leftovers := hasEntries(t, filepath.Join(install.root, ".*")); len(leftovers) != 0 {
		t.Fatalf("leftovers: %v", leftovers)
	}

	// A valid copy is reused: nothing is copied over it.
	before := fileIdentity(installed)
	if again, err := install.install(soon()); err != nil || again != installed || fileIdentity(installed) != before {
		t.Fatalf("reuse: %q, %v, identity changed=%v", again, err, fileIdentity(installed) != before)
	}

	// An invalid copy is moved aside, never run, and replaced.
	if err := os.WriteFile(filepath.Join(installed, "Contents/Resources/data.txt"), []byte("tampered"), 0644); err != nil {
		t.Fatal(err)
	}
	if again, err := install.install(soon()); err != nil || again != installed {
		t.Fatalf("replace: %q, %v", again, err)
	}
	if err := verifyBundleSignature(installed, hash); err != nil {
		t.Fatalf("replacement: %v", err)
	}
	rejected := hasEntries(t, filepath.Join(install.root, ".rejected-*"))
	if len(rejected) != 1 {
		t.Fatalf("rejected: %v", rejected)
	}
	if data, err := os.ReadFile(filepath.Join(rejected[0], "IbudoServer.app/Contents/Resources/data.txt")); err != nil || string(data) != "tampered" {
		t.Fatalf("rejected copy: %q, %v", data, err)
	}

	// Cleanup takes hex names and leftovers, and nothing else.
	for _, name := range []string{"deadbeef", ".staging-x", ".rejected-y", "keep-me", "notes.txt", "ghij"} {
		if err := os.Mkdir(filepath.Join(install.root, name), 0700); err != nil {
			t.Fatal(err)
		}
	}
	install.cleanup()
	var remaining []string
	entries, _ := os.ReadDir(install.root)
	for _, entry := range entries {
		remaining = append(remaining, entry.Name())
	}
	want := []string{"ghij", hash, "keep-me", "notes.txt"}
	slices.Sort(want)
	if !slices.Equal(remaining, want) {
		t.Fatalf("remaining %v, want %v", remaining, want)
	}
}

func TestServerInstallRemovesStagingOnFailure(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	source, hash := signedBundle(t, filepath.Join(dir, "app"))
	install := teamInstall(filepath.Join(dir, "server"), source, hash, verifyBundleSignature)
	if err := os.WriteFile(filepath.Join(source, "Contents/Resources/data.txt"), []byte("changed"), 0644); err != nil {
		t.Fatal(err)
	}
	if _, err := install.install(soon()); err == nil || !strings.Contains(err.Error(), "failed verification") {
		t.Fatalf("err=%v", err)
	}
	if entries, _ := os.ReadDir(install.root); len(entries) != 0 {
		t.Fatalf("left behind: %v", entries)
	}
}

// macOS runs a quarantined copy from a temporary path, which the app then reports as outdated.
func TestServerInstallClearsQuarantine(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	source, hash := signedBundle(t, filepath.Join(dir, "app"))
	quarantined := func(bundle string) (paths []string) {
		t.Helper()
		if err := filepath.WalkDir(bundle, func(path string, _ os.DirEntry, err error) error {
			if err == nil && exec.Command("/usr/bin/xattr", "-p", "com.apple.quarantine", path).Run() == nil {
				paths = append(paths, path)
			}
			return err
		}); err != nil {
			t.Fatal(err)
		}
		return paths
	}
	// What a browser download leaves on every file of the app.
	if output, err := exec.Command("/usr/bin/xattr", "-wr", "com.apple.quarantine", "0081;00000000;Browser;", source).CombinedOutput(); err != nil {
		t.Fatalf("%v: %s", err, output)
	}
	if len(quarantined(source)) == 0 {
		t.Fatal("the source is not quarantined")
	}
	installed, err := teamInstall(filepath.Join(dir, "server"), source, hash, verifyBundleSignature).install(soon())
	if err != nil {
		t.Fatal(err)
	}
	if paths := quarantined(installed); len(paths) != 0 {
		t.Fatalf("still quarantined: %v", paths)
	}
}

func TestVerifyOwnBundle(t *testing.T) {
	t.Parallel()
	executable := "/x/IbudoServer.app/Contents/MacOS/IbudoServer"
	sign := func(team string) func() (string, string, string, bool) {
		return func() (string, string, string, bool) { return "id", team, "abc", true }
	}
	unreadable := func() (string, string, string, bool) { return "", "", "", false }
	pass := func(bundle, hash string) error {
		if bundle != "/x/IbudoServer.app" || hash != "abc" {
			t.Errorf("verified %s %s", bundle, hash)
		}
		return nil
	}
	fail := func(string, string) error { return errors.New("changed") }
	never := func(string, string) error { t.Error("verified without a Team ID"); return nil }
	if err := verifyOwnBundle("/x/terminal-server", sign(""), never); err != nil {
		t.Fatalf("no team: %v", err)
	}
	if err := verifyOwnBundle(executable, unreadable, never); err == nil || !strings.Contains(err.Error(), "could not be read") {
		t.Fatalf("unreadable signature: %v", err)
	}
	if err := verifyOwnBundle(executable, sign("TEAM"), pass); err != nil {
		t.Fatalf("passing: %v", err)
	}
	if err := verifyOwnBundle(executable, sign("TEAM"), fail); err == nil || !strings.Contains(err.Error(), "changed") {
		t.Fatalf("failing: %v", err)
	}
	if err := verifyOwnBundle("/x/terminal-server", sign("TEAM"), pass); err == nil {
		t.Fatal("executable outside a bundle")
	}
}

func TestEnsureCleansUpOnlyAfterTheServerIsReady(t *testing.T) {
	t.Parallel()
	for _, ready := range []bool{true, false} {
		t.Run(fmt.Sprint("ready=", ready), func(t *testing.T) {
			t.Parallel()
			dir := serverProcessTestDir(t)
			source, hash := signedBundle(t, filepath.Join(dir, "app"))
			stateDir := filepath.Join(dir, "state")
			install := teamInstall(stateDir, source, hash, verifyBundleSignature)
			if err := os.MkdirAll(filepath.Join(install.root, "deadbeef"), 0700); err != nil {
				t.Fatal(err)
			}
			stale := filepath.Join(install.root, "deadbeef")
			_, _, err := ensureInstalledServer(filepath.Join(dir, "s"), stateDir, filepath.Join(source, "Contents/MacOS/IbudoServer"), nil, "build", false, false, install,
				func(_, _ string, _ time.Time, bundle string) (string, bool, error) {
					if bundle != install.bundlePath() {
						t.Errorf("launched %s", bundle)
					}
					if _, err := os.Stat(stale); err != nil {
						t.Errorf("cleaned up before the server was ready: %v", err)
					}
					if !ready {
						return "", false, errors.New("not ready")
					}
					return "id", false, nil
				})
			if (err == nil) != ready {
				t.Fatalf("err=%v", err)
			}
			if _, err := os.Stat(stale); ready == (err == nil) {
				t.Fatalf("stale entry present=%v after ready=%v", err == nil, ready)
			}
		})
	}
}

func TestEnsureLaunchesEmbeddedBundleWithoutCopyOut(t *testing.T) {
	t.Parallel()
	for _, c := range []struct{ name, build, team string }{
		{"no build ID", "", "TEAM"},
		{"no Team ID", "build", ""},
	} {
		t.Run(c.name, func(t *testing.T) {
			t.Parallel()
			dir := serverProcessTestDir(t)
			executable := filepath.Join(dir, "IbudoServer.app/Contents/MacOS/IbudoServer")
			install := newServerInstall(filepath.Join(dir, "state"), c.build, executable,
				func() (string, string, string, bool) { return "id", c.team, "abc", true }, func(string, string) error {
					t.Error("verified without copy-out")
					return nil
				})
			if install != nil {
				t.Fatal("copy-out applies")
			}
			var launched string
			if _, _, err := ensureInstalledServer(filepath.Join(dir, "s"), filepath.Join(dir, "state"), executable, nil, c.build, false, false, install,
				func(_, _ string, _ time.Time, bundle string) (string, bool, error) {
					launched = bundle
					return "id", false, nil
				}); err != nil {
				t.Fatal(err)
			}
			if launched != filepath.Join(dir, "IbudoServer.app") {
				t.Fatalf("launched %q", launched)
			}
		})
	}
}

func TestServerInstallWithUnreadableSignature(t *testing.T) {
	t.Parallel()
	unreadable := func() (string, string, string, bool) { return "", "", "", false }
	never := func(string, string) error { t.Error("verified"); return nil }
	if install := newServerInstall("/x/state", "", "/x/IbudoServer.app/Contents/MacOS/IbudoServer", unreadable, never); install != nil {
		t.Fatal("empty build ID must not look further")
	}
	install := newServerInstall("/x/state", "build", "/x/IbudoServer.app/Contents/MacOS/IbudoServer", unreadable, never)
	if install == nil {
		t.Fatal("unreadable signature must not fall back to the embedded bundle")
	}
	if _, err := install.install(soon()); err == nil || !strings.Contains(err.Error(), "could not be read") {
		t.Fatalf("install: %v", err)
	}
	if path := install.executablePath(); path != "" {
		t.Fatalf("executablePath=%q", path)
	}
}

func TestEnsureFailsForTeamSignatureWithoutHash(t *testing.T) {
	t.Parallel()
	dir := serverProcessTestDir(t)
	executable := filepath.Join(dir, "IbudoServer.app/Contents/MacOS/IbudoServer")
	install := newServerInstall(filepath.Join(dir, "state"), "build", executable,
		func() (string, string, string, bool) { return "id", "TEAM", "", true }, verifyBundleSignature)
	_, _, err := ensureInstalledServer(filepath.Join(dir, "s"), filepath.Join(dir, "state"), executable, nil, "build", false, false, install,
		func(string, string, time.Time, string) (string, bool, error) {
			t.Fatal("launched")
			return "", false, nil
		})
	if err == nil || !strings.Contains(err.Error(), "code signature hash") {
		t.Fatalf("err=%v", err)
	}
}

// ownerAndBundle starts a disposable owner and a fake install source whose executable runs
// the self-check through the test binary, noting whether the owner was still alive.
func ownerAndBundle(t *testing.T) (dir, socket, source string, ownerPID int, selfCheckLog string) {
	t.Helper()
	dir = serverProcessTestDir(t)
	socket = filepath.Join(dir, "s")
	owner := startShutdownServer(t, socket)
	testExecutable, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	selfCheckLog = filepath.Join(dir, "self-check.log")
	source = filepath.Join(dir, "app", "IbudoServer.app")
	executable := filepath.Join(source, "Contents/MacOS/IbudoServer")
	if err := os.MkdirAll(filepath.Dir(executable), 0700); err != nil {
		t.Fatal(err)
	}
	script := fmt.Sprintf("#!/bin/sh\nif kill -0 %d 2>/dev/null; then echo alive >> '%s'; else echo stopped >> '%s'; fi\nexec '%s' -test.run=^TestSelfCheckServerProcess$ -- \"$@\"\n",
		owner.Process.Pid, selfCheckLog, selfCheckLog, strings.ReplaceAll(testExecutable, "'", "'\\''"))
	if err := os.WriteFile(executable, []byte(script), 0700); err != nil {
		t.Fatal(err)
	}
	return dir, socket, source, owner.Process.Pid, selfCheckLog
}

func TestRestartInstallsAndChecksBeforeStoppingOwner(t *testing.T) {
	t.Parallel()
	dir, socket, source, ownerPID, selfCheckLog := ownerAndBundle(t)
	var events []string
	install := teamInstall(filepath.Join(dir, "state"), source, "hash1", func(bundle, _ string) error {
		events = append(events, "verify")
		return nil
	})
	_, _, err := ensureInstalledServer(socket, filepath.Join(dir, "state"), filepath.Join(source, "Contents/MacOS/IbudoServer"), nil, "replacement", true, false, install,
		func(socket, _ string, _ time.Time, bundle string) (string, bool, error) {
			events = append(events, "launch")
			if err := syscall.Kill(ownerPID, 0); !errors.Is(err, syscall.ESRCH) {
				t.Errorf("old owner did not exit: %v", err)
			}
			if bundle != install.bundlePath() {
				t.Errorf("launched %s", bundle)
			}
			startShutdownServer(t, socket)
			hello, err := greet(socket)
			return hello.ServerID, false, err
		})
	if err != nil {
		t.Fatal(err)
	}
	if fmt.Sprint(events) != "[verify launch]" {
		t.Fatalf("events %v", events)
	}
	if data, err := os.ReadFile(selfCheckLog); err != nil || string(data) != "alive\n" {
		t.Fatalf("self-check of the installed executable ran after the owner stopped, or not at all: %q, %v", data, err)
	}
}

func TestRestartInstallFailureLeavesOwnerRunning(t *testing.T) {
	t.Parallel()
	dir, socket, source, ownerPID, selfCheckLog := ownerAndBundle(t)
	install := teamInstall(filepath.Join(dir, "state"), source, "hash1", func(string, string) error {
		return errors.New("refused")
	})
	_, _, err := ensureInstalledServer(socket, filepath.Join(dir, "state"), filepath.Join(source, "Contents/MacOS/IbudoServer"), nil, "replacement", true, false, install,
		func(string, string, time.Time, string) (string, bool, error) {
			t.Fatal("launched after a failed install")
			return "", false, nil
		})
	if err == nil || !strings.Contains(err.Error(), "refused") {
		t.Fatalf("err=%v", err)
	}
	if hello, err := greet(socket); err != nil || hello.ServerPID != ownerPID {
		t.Fatalf("owner stopped answering: %+v, %v", hello, err)
	}
	if _, err := os.Stat(selfCheckLog); err == nil {
		t.Fatal("self-check ran after a failed install")
	}
}

// installedCopy puts a clone (or copy) of the test binary where install expects its server.
func installedCopy(t *testing.T, install *serverInstall) string {
	t.Helper()
	path := install.executablePath()
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	// A hard link would not do: the kernel may report either name for the running process.
	// An APFS clone costs no data and is its own file.
	if exec.Command("/bin/cp", "-c", os.Args[0], path).Run() == nil {
		return path
	}
	data, err := os.ReadFile(os.Args[0])
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, data, 0700); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestHealthyServerFromInstalledCopyCostsNoInstallWork(t *testing.T) {
	t.Parallel()
	for _, restart := range []bool{false, true} {
		t.Run(fmt.Sprint("restart=", restart), func(t *testing.T) {
			t.Parallel()
			dir := serverProcessTestDir(t)
			socket := filepath.Join(dir, "s")
			stateDir := filepath.Join(dir, "state")
			install := teamInstall(stateDir, filepath.Join(dir, "app", "IbudoServer.app"), "hash1", func(string, string) error {
				t.Error("verified a bundle for a healthy server")
				return nil
			})
			startShutdownServerWithExecutable(t, socket, installedCopy(t, install))
			id, outdated, err := ensureInstalledServer(socket, stateDir, filepath.Join(dir, "app", "IbudoServer.app/Contents/MacOS/IbudoServer"), nil, buildID, restart, false, install,
				func(string, string, time.Time, string) (string, bool, error) {
					t.Fatal("launched")
					return "", false, nil
				})
			if err != nil || outdated || id == "" {
				t.Fatalf("id=%q outdated=%v err=%v", id, outdated, err)
			}
			if _, err := os.Stat(install.root); err != nil {
				t.Fatalf("test setup: %v", err)
			}
			if entries := hasEntries(t, filepath.Join(install.root, ".*")); len(entries) != 0 {
				t.Fatalf("install work left %v", entries)
			}
		})
	}
}

func TestServerNotRunningFromInstalledCopyIsOutdated(t *testing.T) {
	t.Parallel()
	for _, expectedExists := range []bool{false, true} {
		for _, restart := range []bool{false, true} {
			t.Run(fmt.Sprintf("expected exists=%v restart=%v", expectedExists, restart), func(t *testing.T) {
				t.Parallel()
				dir := serverProcessTestDir(t)
				socket := filepath.Join(dir, "s")
				install := teamInstall(filepath.Join(dir, "state"), filepath.Join(dir, "app", "IbudoServer.app"), "hash1", nil)
				if expectedExists {
					installedCopy(t, install)
				}
				owner := startShutdownServer(t, socket)
				checked, launched := false, false
				_, outdated, err := ensureServerWithOptions(socket, filepath.Join(dir, "state"), "", buildID, restart,
					func(string, time.Time) error { checked = true; return nil },
					func(string, string, time.Time) (string, bool, error) {
						launched = true
						if err := syscall.Kill(owner.Process.Pid, 0); !errors.Is(err, syscall.ESRCH) {
							t.Errorf("old owner did not exit: %v", err)
						}
						return "replacement", false, nil
					}, ensureOptions{installedExecutable: install.executablePath()})
				if err != nil {
					t.Fatal(err)
				}
				if restart && (!checked || !launched || outdated) {
					t.Fatalf("restart: checked=%v launched=%v outdated=%v", checked, launched, outdated)
				}
				if !restart && (!outdated || checked || launched) {
					t.Fatalf("ensure: checked=%v launched=%v outdated=%v", checked, launched, outdated)
				}
			})
		}
	}
}

func TestRunsFromOtherFile(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	expected := filepath.Join(dir, "expected")
	other := filepath.Join(dir, "other")
	link := filepath.Join(dir, "link")
	for _, path := range []string{expected, other} {
		if err := os.WriteFile(path, nil, 0700); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink(expected, link); err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		name, running, expected string
		other                   bool
	}{
		{"same file", expected, expected, false},
		{"through a link", link, expected, false},
		{"another file", other, expected, true},
		{"expected missing", other, filepath.Join(dir, "missing"), true},
		{"running unknown", "", expected, false},
	} {
		if got := runsFromOtherFile(c.running, c.expected); got != c.other {
			t.Errorf("%s: %v", c.name, got)
		}
	}
}

func TestSSHHelperRootFallsBackToServerBundle(t *testing.T) {
	t.Parallel()
	executable := filepath.Join("/x", "IbudoServer.app", "Contents", "MacOS", "IbudoServer")
	if got, want := sshHelperRootFor("", executable), "/x/IbudoServer.app/Contents/Resources/remote-helpers"; got != want {
		t.Fatalf("got %q", got)
	}
	if got := sshHelperRootFor("/flag", executable); got != "/flag" {
		t.Fatalf("got %q", got)
	}
	if got := sshHelperRootFor("", "/x/terminal-server"); got != "" {
		t.Fatalf("got %q", got)
	}
}
