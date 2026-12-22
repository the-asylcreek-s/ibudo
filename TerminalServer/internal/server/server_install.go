package server

import (
	"context"
	"errors"
	"fmt"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

// serverInstall is the per-user copy a team-signed server runs from, so that replacing the app
// does not replace the running server's files. The copy lives at <root>/<hash>/<name>.app,
// where hash is the code directory hash of the bundle the launcher shipped with.
type serverInstall struct {
	root, hash, source, bundleName, executableName string
	// err is set when the install cannot be made; it surfaces when an install is needed.
	err    error
	verify func(bundle, hash string) error
}

var errSignatureUnreadable = errors.New("the code signature of the server could not be read or does not match the files on disk")

// newServerInstall is nil unless the build ID is set and the launcher is signed with a Team ID.
// An unreadable signature is not "no Team ID": the install fails instead of launching the embedded bundle.
func newServerInstall(stateDir, build, executable string, signature func() (string, string, string, bool), verify func(bundle, hash string) error) *serverInstall {
	if build == "" {
		return nil
	}
	_, team, hash, ok := signature()
	if !ok {
		return &serverInstall{err: errSignatureUnreadable}
	}
	if team == "" {
		return nil
	}
	install := &serverInstall{root: filepath.Clean(stateDir) + "-versions", hash: hash, verify: verify}
	switch {
	case hash == "":
		install.err = errors.New("cannot read the code signature hash of the local server")
	case executable == "":
		install.err = errors.New("cannot find the local server executable")
	default:
		bundle, err := serverBundle(executable)
		if err != nil {
			install.err = err
			break
		}
		install.source = bundle
		install.bundleName = filepath.Base(bundle)
		install.executableName = filepath.Base(executable)
	}
	return install
}

func (i *serverInstall) bundlePath() string {
	return filepath.Join(i.root, i.hash, i.bundleName)
}

func (i *serverInstall) executableIn(bundle string) string {
	return filepath.Join(bundle, "Contents", "MacOS", i.executableName)
}

// executablePath is "" when the install cannot be made.
func (i *serverInstall) executablePath() string {
	if i.err != nil {
		return ""
	}
	return i.executableIn(i.bundlePath())
}

// notSymlink refuses links and anything missing.
func notSymlink(path string) error {
	info, err := os.Lstat(path)
	if err != nil {
		return err
	}
	if info.Mode()&os.ModeSymlink != 0 {
		return fmt.Errorf("refusing symbolic link: %s", path)
	}
	return nil
}

func (i *serverInstall) check(bundle string) error {
	for _, path := range []string{i.root, filepath.Dir(bundle), bundle} {
		if err := notSymlink(path); err != nil {
			return err
		}
	}
	return i.verify(bundle, i.hash)
}

// install returns a verified bundle to launch. The caller holds the startup lock.
func (i *serverInstall) install(deadline time.Time) (string, error) {
	if i.err != nil {
		return "", i.err
	}
	if err := os.MkdirAll(i.root, 0700); err != nil {
		return "", err
	}
	if err := notSymlink(i.root); err != nil {
		return "", err
	}
	destination := i.bundlePath()
	if _, err := os.Lstat(filepath.Dir(destination)); err == nil {
		if i.check(destination) == nil {
			return destination, nil
		}
		// Never run a copy that fails verification; keep it aside rather than deleting evidence.
		rejected, err := os.MkdirTemp(i.root, ".rejected-")
		if err != nil {
			return "", err
		}
		// The startup lock keeps the freed name ours until the rename.
		if err := os.Remove(rejected); err != nil {
			return "", err
		}
		if err := os.Rename(filepath.Dir(destination), rejected); err != nil {
			return "", err
		}
	}
	return destination, i.copyIn(destination, deadline)
}

func (i *serverInstall) copyIn(destination string, deadline time.Time) (err error) {
	staging, err := os.MkdirTemp(i.root, ".staging-")
	if err != nil {
		return err
	}
	defer func() {
		if err != nil {
			os.RemoveAll(staging)
		}
	}()
	ctx, cancel := context.WithDeadline(context.Background(), deadline)
	defer cancel()
	staged := filepath.Join(staging, i.bundleName)
	if output, err := exec.CommandContext(ctx, "/usr/bin/ditto", i.source, staged).CombinedOutput(); err != nil {
		return fmt.Errorf("copy the local server: %w: %s", err, strings.TrimSpace(string(output)))
	}
	// ditto keeps the quarantine flag of a downloaded app, even with --noqtn. macOS would then run this
	// copy from a temporary path, and a server that is not at its installed path counts as outdated.
	if output, err := exec.CommandContext(ctx, "/usr/bin/xattr", "-dr", "com.apple.quarantine", staged).CombinedOutput(); err != nil {
		return fmt.Errorf("clear the quarantine flag of the local server: %w: %s", err, strings.TrimSpace(string(output)))
	}
	if err := i.verify(staged, i.hash); err != nil {
		return fmt.Errorf("copied local server failed verification: %w", err)
	}
	if err := os.Chmod(staging, 0700); err != nil {
		return err
	}
	return os.Rename(staging, filepath.Dir(destination))
}

// verifyOwnBundle is the server's check of its own files when it starts. The installed copy is in a
// folder its user can write to, and nothing else looks at it after the launcher verified it. A
// server without a Team ID (ad hoc, unsigned, development) is not checked, but one whose signature
// cannot be read is refused.
func verifyOwnBundle(executable string, signature func() (string, string, string, bool), verify func(bundle, hash string) error) error {
	_, team, hash, ok := signature()
	if !ok {
		return errSignatureUnreadable
	}
	if team == "" {
		return nil
	}
	bundle, err := serverBundle(executable)
	if err != nil {
		return err
	}
	if err := verify(bundle, hash); err != nil {
		return fmt.Errorf("the installed server failed verification: %w", err)
	}
	return nil
}

func isHexName(name string) bool {
	for _, r := range name {
		if !(r >= '0' && r <= '9' || r >= 'a' && r <= 'f' || r >= 'A' && r <= 'F') {
			return false
		}
	}
	return name != ""
}

// cleanup removes other versions and leftovers. Call it only once the installed server has answered.
func (i *serverInstall) cleanup() {
	entries, err := os.ReadDir(i.root)
	if err != nil {
		log.Printf("local server cleanup: %v", err)
		return
	}
	for _, entry := range entries {
		name := entry.Name()
		if name == i.hash || !(isHexName(name) || strings.HasPrefix(name, ".staging-") || strings.HasPrefix(name, ".rejected-")) {
			continue
		}
		if err := os.RemoveAll(filepath.Join(i.root, name)); err != nil {
			log.Printf("local server cleanup: %v", err)
		}
	}
}
