package main

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

func TestHostPeerFixture(t *testing.T) {
	path := os.Getenv("IBUDO_PEER_FIXTURE_SOCKET")
	if path == "" {
		t.Skip("subprocess fixture only")
	}
	connection, err := net.Dial("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer connection.Close()
	connection.SetDeadline(time.Now().Add(10 * time.Second))
	if _, err = connection.Write([]byte("{}\n")); err != nil {
		t.Fatal(err)
	}
	var ack [1]byte
	if _, err = io.ReadFull(connection, ack[:]); err != nil {
		t.Fatal(err)
	}
}
func TestHostPeerCode(t *testing.T) {
	directory, err := os.MkdirTemp("", "ibudo-peer-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(directory)
	expected := makeHostPeerBundle(t, filepath.Join(directory, "Owner.app"))
	copied := makeHostPeerBundle(t, filepath.Join(directory, "Copy.app"))
	for _, test := range []struct {
		name, executable string
		allowed          bool
		forwarded        bool
	}{
		{"matching signed owner", expected, true, false},
		{"same code different executable path", copied, false, false},
		{"signed owner through relay", expected, false, true},
	} {
		t.Run(test.name, func(t *testing.T) {
			socket := filepath.Join(directory, "s")
			listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: socket, Net: "unix"})
			if err != nil {
				t.Fatal(err)
			}
			defer listener.Close()
			listener.SetDeadline(time.Now().Add(10 * time.Second))
			clientSocket := socket
			var relayResult chan error
			if test.forwarded {
				clientSocket = filepath.Join(directory, "relay")
				relay, err := net.ListenUnix("unix", &net.UnixAddr{Name: clientSocket, Net: "unix"})
				if err != nil {
					t.Fatal(err)
				}
				defer relay.Close()
				relay.SetDeadline(time.Now().Add(10 * time.Second))
				relayResult = make(chan error, 1)
				go func() {
					result := forwardHostPeerFixture(relay, socket, filepath.Join(directory, "Owner.app"))
					relayResult <- result
					if result != nil {
						listener.Close()
					}
				}()
			}
			command := exec.Command(test.executable, "-test.run=^TestHostPeerFixture$", "-test.count=1")
			command.Env = append(os.Environ(), "IBUDO_PEER_FIXTURE_SOCKET="+clientSocket)
			if err = command.Start(); err != nil {
				t.Fatal(err)
			}
			defer func() { command.Process.Kill(); command.Wait() }()
			conn, err := listener.AcceptUnix()
			if err != nil {
				t.Fatal(err)
			}
			defer conn.Close()
			conn.SetDeadline(time.Now().Add(10 * time.Second))
			if _, err = bufio.NewReader(conn).ReadString('\n'); err != nil {
				t.Fatal(err)
			}
			peer := verifyHostPeer(conn, filepath.Join(directory, "Owner.app"))
			if peer.directOwnerGUI != test.allowed {
				t.Errorf("peer authorization=%v want %v", peer.directOwnerGUI, test.allowed)
			}
			if _, err = conn.Write([]byte{1}); err != nil {
				t.Fatal(err)
			}
			if err = command.Wait(); err != nil {
				t.Fatal(err)
			}
			if relayResult != nil {
				if err := <-relayResult; err != nil {
					t.Fatal(err)
				}
			}
		})
	}
}
func makeHostPeerBundle(t *testing.T, bundle string) string {
	t.Helper()
	executable := filepath.Join(bundle, "Contents", "MacOS", "PeerFixture")
	if err := os.MkdirAll(filepath.Dir(executable), 0700); err != nil {
		t.Fatal(err)
	}
	current, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	source, err := os.Open(current)
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	target, err := os.OpenFile(executable, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0700)
	if err != nil {
		t.Fatal(err)
	}
	_, err = io.Copy(target, source)
	closeErr := target.Close()
	if err != nil || closeErr != nil {
		t.Fatal(err, closeErr)
	}
	plist := `<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.ibudo.peer-fixture</string><key>CFBundleExecutable</key><string>PeerFixture</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string></dict></plist>`
	if err = os.WriteFile(filepath.Join(bundle, "Contents", "Info.plist"), []byte(plist), 0600); err != nil {
		t.Fatal(err)
	}
	command := exec.Command("/usr/bin/codesign", "--force", "--sign", "-", bundle)
	if output, err := command.CombinedOutput(); err != nil {
		t.Fatalf("sign fixture: %v %s", err, output)
	}
	return executable
}

func forwardHostPeerFixture(listener *net.UnixListener, target, owner string) error {
	source, err := listener.AcceptUnix()
	if err != nil {
		return err
	}
	defer source.Close()
	source.SetDeadline(time.Now().Add(10 * time.Second))
	request, err := bufio.NewReader(source).ReadBytes('\n')
	if err != nil {
		return err
	}
	if !verifyHostPeer(source, owner).directOwnerGUI {
		return fmt.Errorf("relay source was not the signed owner")
	}
	destination, err := net.Dial("unix", target)
	if err != nil {
		return err
	}
	defer destination.Close()
	destination.SetDeadline(time.Now().Add(10 * time.Second))
	if _, err = destination.Write(request); err != nil {
		return err
	}
	var reply [1]byte
	if _, err = io.ReadFull(destination, reply[:]); err != nil {
		return err
	}
	_, err = source.Write(reply[:])
	return err
}

func TestExpectedGUICache(t *testing.T) {
	bundle := filepath.Join(t.TempDir(), "Owner.app")
	executable := makeHostPeerBundle(t, bundle)
	var cache hostGUIValidationCache
	validations := 0
	validate := func(path string) (hostGUIIdentity, bool) {
		validations++
		return validateExpectedGUI(path)
	}
	expect := func(want bool, count int) {
		t.Helper()
		if _, ok := cache.expected(bundle, validate); ok != want {
			t.Fatalf("validation success=%v want %v", ok, want)
		}
		if validations != count {
			t.Fatalf("static validations=%d want %d", validations, count)
		}
	}
	var callers sync.WaitGroup
	for range 16 {
		callers.Go(func() {
			if _, ok := cache.expected(bundle, validate); !ok {
				t.Error("concurrent cache lookup failed")
			}
		})
	}
	callers.Wait()
	expect(true, 1)

	// A timestamp-only change and an atomic replacement must both revalidate.
	future := time.Now().Add(time.Hour)
	if err := os.Chtimes(executable, future, future); err != nil {
		t.Fatal(err)
	}
	expect(true, 2)
	original, err := os.ReadFile(executable)
	if err != nil {
		t.Fatal(err)
	}
	replacement := executable + ".new"
	if err := os.WriteFile(replacement, original, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(replacement, executable); err != nil {
		t.Fatal(err)
	}
	expect(true, 3)

	plist := filepath.Join(bundle, "Contents", "Info.plist")
	if err := os.Chtimes(plist, future, future); err != nil {
		t.Fatal(err)
	}
	expect(true, 4)

	// Strict validation rejects unexpected seal entries even without resource checks.
	extra := filepath.Join(bundle, "Contents", "_CodeSignature", "Unexpected")
	if err := os.WriteFile(extra, nil, 0600); err != nil {
		t.Fatal(err)
	}
	expect(false, 5)
	if err := os.Remove(extra); err != nil {
		t.Fatal(err)
	}
	expect(true, 6)

	// Corrupt the Mach-O header, retry the failure, then restore valid signed code.
	corrupt := append([]byte(nil), original...)
	corrupt[0] ^= 0xff
	if err := os.WriteFile(executable, corrupt, 0700); err != nil {
		t.Fatal(err)
	}
	expect(false, 7)
	expect(false, 8)
	if err := os.WriteFile(executable, original, 0700); err != nil {
		t.Fatal(err)
	}
	expect(true, 9)

	if err := os.Remove(executable); err != nil {
		t.Fatal(err)
	}
	expect(false, 9)
}

func TestExpectedGUICacheRejectsChangeDuringValidation(t *testing.T) {
	bundle := filepath.Join(t.TempDir(), "Owner.app")
	executable := makeHostPeerBundle(t, bundle)
	var cache hostGUIValidationCache
	validate := func(path string) (hostGUIIdentity, bool) {
		identity, ok := validateExpectedGUI(path)
		future := time.Now().Add(time.Hour)
		if err := os.Chtimes(executable, future, future); err != nil {
			t.Fatal(err)
		}
		return identity, ok
	}
	if _, ok := cache.expected(bundle, validate); ok {
		t.Fatal("cached a bundle changed during validation")
	}
	if cache.valid {
		t.Fatal("change during validation left a valid cache entry")
	}
	if _, ok := cache.expected(bundle, validateExpectedGUI); !ok {
		t.Fatal("stable bundle did not recover")
	}
}

func BenchmarkExpectedGUI(b *testing.B) {
	bundle := os.Getenv("IBUDO_BENCH_GUI_BUNDLE")
	if bundle == "" {
		b.Skip("set IBUDO_BENCH_GUI_BUNDLE to a signed GUI bundle")
	}
	b.Run("strict-static", func(b *testing.B) {
		for b.Loop() {
			if _, ok := validateExpectedGUI(bundle); !ok {
				b.Fatal("static validation failed")
			}
		}
	})
	b.Run("cached", func(b *testing.B) {
		var cache hostGUIValidationCache
		if _, ok := cache.expected(bundle, validateExpectedGUI); !ok {
			b.Fatal("initial validation failed")
		}
		for b.Loop() {
			if _, ok := cache.expected(bundle, validateExpectedGUI); !ok {
				b.Fatal("cache lookup failed")
			}
		}
	})
}
