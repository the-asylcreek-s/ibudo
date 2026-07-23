package remotecwd

import (
	"encoding/base64"
	"errors"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

func listenUnixFixture(t *testing.T, path string) *net.UnixListener {
	t.Helper()
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(path, 0600); err != nil {
		t.Fatal(err)
	}
	return listener
}

func socketDirectoryFixture(t *testing.T) string {
	t.Helper()
	directory, err := os.MkdirTemp("/tmp", "ibudo-cwd-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(directory) })
	return directory
}

func TestPublicationResolvesExactOwnerOnlyLocatorWithoutScanning(t *testing.T) {
	root := filepath.Join(t.TempDir(), "remote-cwd-v1")
	socketDirectory := socketDirectoryFixture(t)
	if err := os.Chmod(socketDirectory, 0700); err != nil {
		t.Fatal(err)
	}
	socketPath := filepath.Join(socketDirectory, "remote-tool-v1.sock")
	listener := listenUnixFixture(t, socketPath)
	defer listener.Close()
	publication, err := Publish(root, "202122232425262728292a2b2c2d2e2f", socketPath)
	if err != nil {
		t.Fatal(err)
	}
	resolved, err := Resolve(root, "202122232425262728292a2b2c2d2e2f")
	if err != nil || resolved != socketPath {
		t.Fatalf("resolved=%q err=%v", resolved, err)
	}
	if err := publication.Close(); err != nil {
		t.Fatal(err)
	}
}

func TestOldPublicationCannotDeleteReplacement(t *testing.T) {
	root := filepath.Join(t.TempDir(), "remote-cwd-v1")
	directory := socketDirectoryFixture(t)
	if err := os.Chmod(directory, 0700); err != nil {
		t.Fatal(err)
	}
	firstPath := filepath.Join(directory, "first.sock")
	secondPath := filepath.Join(directory, "second.sock")
	firstListener := listenUnixFixture(t, firstPath)
	defer firstListener.Close()
	secondListener := listenUnixFixture(t, secondPath)
	defer secondListener.Close()
	first, err := Publish(root, "202122232425262728292a2b2c2d2e2f", firstPath)
	if err != nil {
		t.Fatal(err)
	}
	second, err := Publish(root, "202122232425262728292a2b2c2d2e2f", secondPath)
	if err != nil {
		t.Fatal(err)
	}
	defer second.Close()
	if err := first.Close(); err != nil {
		t.Fatal(err)
	}
	resolved, err := Resolve(root, "202122232425262728292a2b2c2d2e2f")
	if err != nil || resolved != secondPath {
		t.Fatalf("replacement resolved=%q err=%v", resolved, err)
	}
}

func TestTwoProcessCleanupClaimantsCannotDeleteNewestPublication(t *testing.T) {
	root, locator, firstPath, secondPath, closeFixtures := publicationReplacementFixture(t)
	defer closeFixtures()
	first, err := Publish(root, locator, firstPath)
	if err != nil {
		t.Fatal(err)
	}
	oldContent, err := os.ReadFile(filepath.Join(root, locator))
	if err != nil {
		t.Fatal(err)
	}
	second, err := Publish(root, locator, secondPath)
	if err != nil {
		t.Fatal(err)
	}
	defer second.Close()

	commands := []*exec.Cmd{
		discoveryCleanupProcess(t, root, locator, string(oldContent)),
		discoveryCleanupProcess(t, root, locator, string(oldContent)),
	}
	for _, command := range commands {
		if err := command.Start(); err != nil {
			t.Fatal(err)
		}
	}
	for _, command := range commands {
		_ = command.Wait()
	}
	if resolved, err := Resolve(root, locator); err != nil || resolved != secondPath {
		t.Fatalf("newest resolved=%q err=%v", resolved, err)
	}
	if err := first.Close(); err != nil {
		t.Fatal(err)
	}
	assertNoClaimResidue(t, root)
}

func TestDiscoveryCleanupProcessHelper(t *testing.T) {
	if os.Getenv("IBUDO_DISCOVERY_HELPER") != "cleanup" {
		return
	}
	content, err := base64.RawStdEncoding.DecodeString(os.Getenv("IBUDO_DISCOVERY_CONTENT"))
	if err != nil {
		os.Exit(10)
	}
	path := filepath.Join(os.Getenv("IBUDO_DISCOVERY_ROOT"), os.Getenv("IBUDO_DISCOVERY_LOCATOR"))
	if err := removePublicationIfMatches(path, string(content)); err != nil {
		os.Exit(11)
	}
	os.Exit(0)
}

func TestRapidReplacementAndOldCloseAlwaysKeepsNewest(t *testing.T) {
	root, locator, firstPath, secondPath, closeFixtures := publicationReplacementFixture(t)
	defer closeFixtures()
	var old *Publication
	for index := 0; index < 32; index++ {
		path := firstPath
		if index%2 == 1 {
			path = secondPath
		}
		current, err := Publish(root, locator, path)
		if err != nil {
			t.Fatal(err)
		}
		if old != nil {
			if err := old.Close(); err != nil {
				t.Fatal(err)
			}
		}
		if resolved, err := Resolve(root, locator); err != nil || resolved != path {
			t.Fatalf("iteration=%d resolved=%q err=%v", index, resolved, err)
		}
		old = current
	}
	defer old.Close()
}

func TestBusyNamespaceLockFailsFastWithoutMutation(t *testing.T) {
	root, locator, firstPath, _, closeFixtures := publicationReplacementFixture(t)
	defer closeFixtures()
	publication, err := Publish(root, locator, firstPath)
	if err != nil {
		t.Fatal(err)
	}
	lock, err := openFixedNamespaceLock(root)
	if err != nil {
		t.Fatal(err)
	}
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		t.Fatal(err)
	}
	started := time.Now()
	if err := publication.Close(); err == nil {
		t.Fatal("busy cleanup succeeded")
	}
	if elapsed := time.Since(started); elapsed > 150*time.Millisecond {
		t.Fatalf("busy cleanup took %s", elapsed)
	}
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_UN); err != nil {
		t.Fatal(err)
	}
	if err := lock.Close(); err != nil {
		t.Fatal(err)
	}
	if resolved, err := Resolve(root, locator); err != nil || resolved != firstPath {
		t.Fatalf("busy cleanup mutated mapping resolved=%q err=%v", resolved, err)
	}
}

func TestReplacementPublishWaitsForCleanupHoldingNamespaceLock(t *testing.T) {
	root, locator, firstPath, secondPath, closeFixtures := publicationReplacementFixture(t)
	defer closeFixtures()
	first, err := Publish(root, locator, firstPath)
	if err != nil {
		t.Fatal(err)
	}
	originalRead := readPublication
	cleanupHoldingLock := make(chan struct{})
	releaseCleanup := make(chan struct{})
	readPublication = func(path string) ([]byte, error) {
		close(cleanupHoldingLock)
		<-releaseCleanup
		return originalRead(path)
	}
	t.Cleanup(func() { readPublication = originalRead })
	cleanupDone := make(chan error, 1)
	go func() { cleanupDone <- first.Close() }()
	<-cleanupHoldingLock

	type publishResult struct {
		publication *Publication
		err         error
	}
	publishDone := make(chan publishResult, 1)
	go func() {
		publication, err := Publish(root, locator, secondPath)
		publishDone <- publishResult{publication: publication, err: err}
	}()
	select {
	case result := <-publishDone:
		t.Fatalf("publish returned while cleanup held lock: %v", result.err)
	case <-time.After(40 * time.Millisecond):
	}
	close(releaseCleanup)
	if err := <-cleanupDone; err != nil {
		t.Fatal(err)
	}
	readPublication = originalRead
	result := <-publishDone
	if result.err != nil {
		t.Fatal(result.err)
	}
	defer result.publication.Close()
	if resolved, err := Resolve(root, locator); err != nil || resolved != secondPath {
		t.Fatalf("replacement resolved=%q err=%v", resolved, err)
	}
}

func TestPublishTimesOutOnBusyNamespaceWithoutMutation(t *testing.T) {
	root, locator, firstPath, secondPath, closeFixtures := publicationReplacementFixture(t)
	defer closeFixtures()
	publication, err := Publish(root, locator, firstPath)
	if err != nil {
		t.Fatal(err)
	}
	defer publication.Close()
	lock, err := openFixedNamespaceLock(root)
	if err != nil {
		t.Fatal(err)
	}
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		t.Fatal(err)
	}
	started := time.Now()
	if _, err := Publish(root, locator, secondPath); err == nil {
		t.Fatal("publish succeeded while namespace remained busy")
	}
	elapsed := time.Since(started)
	if elapsed < 400*time.Millisecond || elapsed > 900*time.Millisecond {
		t.Fatalf("publish timeout took %s", elapsed)
	}
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_UN); err != nil {
		t.Fatal(err)
	}
	if err := lock.Close(); err != nil {
		t.Fatal(err)
	}
	if resolved, err := Resolve(root, locator); err != nil || resolved != firstPath {
		t.Fatalf("busy publish mutated mapping resolved=%q err=%v", resolved, err)
	}
}

func TestResolveStaleCleanupLeavesMappingWhenNamespaceBusy(t *testing.T) {
	root, locator, stalePath, replacementPath, closeFixtures := publicationReplacementFixture(t)
	publication, err := Publish(root, locator, stalePath)
	if err != nil {
		t.Fatal(err)
	}
	closeFixtures()
	lock, err := openFixedNamespaceLock(root)
	if err != nil {
		t.Fatal(err)
	}
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		t.Fatal(err)
	}
	if _, err := Resolve(root, locator); err == nil {
		t.Fatal("stale resolve unexpectedly succeeded")
	}
	if _, err := os.Lstat(filepath.Join(root, locator)); err != nil {
		t.Fatalf("busy stale cleanup removed mapping: %v", err)
	}
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_UN); err != nil {
		t.Fatal(err)
	}
	if err := lock.Close(); err != nil {
		t.Fatal(err)
	}
	replacementListener := listenUnixFixture(t, replacementPath)
	defer replacementListener.Close()
	replacement, err := Publish(root, locator, replacementPath)
	if err != nil {
		t.Fatal(err)
	}
	defer replacement.Close()
	if resolved, err := Resolve(root, locator); err != nil || resolved != replacementPath {
		t.Fatalf("replacement resolved=%q err=%v", resolved, err)
	}
	_ = publication.Close()
}

func TestPublicationMutationFailuresDoNotLoseMapping(t *testing.T) {
	failure := errors.New("injected publication failure")
	for _, name := range []string{"open", "lstat", "lock", "read", "rename", "remove", "unlock", "close"} {
		t.Run(name, func(t *testing.T) {
			root, locator, firstPath, secondPath, closeFixtures := publicationReplacementFixture(t)
			defer closeFixtures()
			first, err := Publish(root, locator, firstPath)
			if err != nil {
				t.Fatal(err)
			}
			restore := installDiscoveryFailure(name, failure)
			var operationErr error
			if name == "rename" || name == "unlock" || name == "close" {
				_, operationErr = Publish(root, locator, secondPath)
			} else {
				operationErr = first.Close()
			}
			restore()
			if operationErr == nil {
				t.Fatal("injected failure was not propagated")
			}
			expected := firstPath
			if name == "unlock" || name == "close" {
				expected = secondPath
			}
			if resolved, err := Resolve(root, locator); err != nil || resolved != expected {
				t.Fatalf("failure=%s resolved=%q err=%v", name, resolved, err)
			}
			assertNoClaimResidue(t, root)
		})
	}
}

func TestMoreThanEightConcurrentPublicationsRemainAddressable(t *testing.T) {
	root := filepath.Join(t.TempDir(), "remote-cwd-v1")
	directory := socketDirectoryFixture(t)
	if err := os.Chmod(directory, 0700); err != nil {
		t.Fatal(err)
	}
	type fixture struct {
		locator string
		path    string
	}
	fixtures := make([]fixture, 12)
	publications := make(chan *Publication, len(fixtures))
	errors := make(chan error, len(fixtures))
	start := make(chan struct{})
	var ready sync.WaitGroup
	ready.Add(len(fixtures))
	for index := 0; index < 12; index++ {
		locator := "0000000000000000000000000000000" + string("0123456789ab"[index])
		path := filepath.Join(directory, locator+".sock")
		listener := listenUnixFixture(t, path)
		defer listener.Close()
		fixtures[index] = fixture{locator: locator, path: path}
		go func() {
			ready.Done()
			<-start
			publication, err := Publish(root, locator, path)
			if err != nil {
				errors <- err
				return
			}
			publications <- publication
		}()
	}
	ready.Wait()
	close(start)
	for range fixtures {
		select {
		case err := <-errors:
			t.Fatal(err)
		case publication := <-publications:
			defer publication.Close()
		case <-time.After(2 * time.Second):
			t.Fatal("concurrent publication timed out")
		}
	}
	for _, fixture := range fixtures {
		if resolved, err := Resolve(root, fixture.locator); err != nil || resolved != fixture.path {
			t.Fatalf("locator=%s resolved=%q err=%v", fixture.locator, resolved, err)
		}
	}
}

func TestResolveRejectsWrongModesAndWrongLocator(t *testing.T) {
	root := filepath.Join(t.TempDir(), "remote-cwd-v1")
	directory := socketDirectoryFixture(t)
	path := filepath.Join(directory, "cwd.sock")
	listener := listenUnixFixture(t, path)
	defer listener.Close()
	locator := "202122232425262728292a2b2c2d2e2f"
	if _, err := Publish(root, locator, path); err != nil {
		t.Fatal(err)
	}
	if _, err := Resolve(root, "302122232425262728292a2b2c2d2e2f"); err == nil {
		t.Fatal("wrong locator resolved")
	}
	if err := os.Chmod(filepath.Join(root, locator), 0644); err != nil {
		t.Fatal(err)
	}
	if _, err := Resolve(root, locator); err == nil {
		t.Fatal("insecure publication mode resolved")
	}
}

func TestResolveRejectsWrongOwnerThroughInjectedIdentitySeam(t *testing.T) {
	root := filepath.Join(t.TempDir(), "remote-cwd-v1")
	directory := socketDirectoryFixture(t)
	path := filepath.Join(directory, "cwd.sock")
	listener := listenUnixFixture(t, path)
	defer listener.Close()
	locator := "202122232425262728292a2b2c2d2e2f"
	if _, err := Publish(root, locator, path); err != nil {
		t.Fatal(err)
	}
	original := fileOwnerUID
	fileOwnerUID = func(os.FileInfo) (uint32, bool) { return currentEffectiveUID() + 1, true }
	t.Cleanup(func() { fileOwnerUID = original })
	if _, err := Resolve(root, locator); err == nil {
		t.Fatal("wrong-owner publication resolved")
	}
}

func publicationReplacementFixture(t *testing.T) (string, string, string, string, func()) {
	t.Helper()
	root := filepath.Join(t.TempDir(), "remote-cwd-v1")
	directory := socketDirectoryFixture(t)
	if err := os.Chmod(directory, 0700); err != nil {
		t.Fatal(err)
	}
	firstPath := filepath.Join(directory, "first.sock")
	secondPath := filepath.Join(directory, "second.sock")
	firstListener := listenUnixFixture(t, firstPath)
	secondListener := listenUnixFixture(t, secondPath)
	closeFixtures := func() {
		_ = firstListener.Close()
		_ = secondListener.Close()
	}
	return root, "202122232425262728292a2b2c2d2e2f", firstPath, secondPath, closeFixtures
}

func discoveryCleanupProcess(t *testing.T, root, locator, content string) *exec.Cmd {
	t.Helper()
	command := exec.Command(os.Args[0], "-test.run=^TestDiscoveryCleanupProcessHelper$")
	command.Env = append(os.Environ(),
		"IBUDO_DISCOVERY_HELPER=cleanup",
		"IBUDO_DISCOVERY_ROOT="+root,
		"IBUDO_DISCOVERY_LOCATOR="+locator,
		"IBUDO_DISCOVERY_CONTENT="+base64.RawStdEncoding.EncodeToString([]byte(content)),
	)
	return command
}

func installDiscoveryFailure(name string, failure error) func() {
	originalOpen := openNamespaceLock
	originalLstat := lstatNode
	originalRead := readPublication
	originalRename := renamePublication
	originalRemove := removePublication
	originalFlock := flockNamespace
	originalClose := closeNamespaceLock
	switch name {
	case "open":
		openNamespaceLock = func(string, int, os.FileMode) (*os.File, error) { return nil, failure }
	case "lstat":
		lstatNode = func(string) (os.FileInfo, error) { return nil, failure }
	case "read":
		readPublication = func(string) ([]byte, error) { return nil, failure }
	case "lock":
		flockNamespace = func(int, int) error { return failure }
	case "rename":
		renamePublication = func(string, string) error { return failure }
	case "remove":
		removePublication = func(string) error { return failure }
	case "unlock":
		flockNamespace = func(fd int, operation int) error {
			if operation == syscall.LOCK_UN {
				return failure
			}
			return syscall.Flock(fd, operation)
		}
	case "close":
		closeNamespaceLock = func(file *os.File) error {
			_ = file.Close()
			return failure
		}
	}
	return func() {
		openNamespaceLock = originalOpen
		lstatNode = originalLstat
		readPublication = originalRead
		renamePublication = originalRename
		removePublication = originalRemove
		flockNamespace = originalFlock
		closeNamespaceLock = originalClose
	}
}

func assertNoClaimResidue(t *testing.T, root string) {
	t.Helper()
	entries, err := os.ReadDir(root)
	if err != nil {
		t.Fatal(err)
	}
	for _, entry := range entries {
		if strings.Contains(entry.Name(), ".claim-") {
			t.Fatalf("claim residue=%q", entry.Name())
		}
	}
}
