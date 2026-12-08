package server

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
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
	t.Parallel()
	directory, err := os.MkdirTemp("", "ibudo-peer-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(directory) })
	expected := makeHostPeerBundle(t, filepath.Join(directory, "Owner.app"))
	copied := makeHostPeerBundle(t, filepath.Join(directory, "Copy.app"))
	for i, test := range []struct {
		name, executable string
		allowed          bool
		forwarded        bool
	}{
		{"matching signed owner", expected, true, false},
		{"same code different executable path", copied, false, false},
		{"signed owner through relay", expected, false, true},
	} {
		t.Run(test.name, func(t *testing.T) {
			t.Parallel()
			socket := filepath.Join(directory, fmt.Sprintf("s-%d", i))
			listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: socket, Net: "unix"})
			if err != nil {
				t.Fatal(err)
			}
			defer listener.Close()
			listener.SetDeadline(time.Now().Add(10 * time.Second))
			clientSocket := socket
			var relayResult chan error
			if test.forwarded {
				clientSocket = filepath.Join(directory, fmt.Sprintf("r-%d", i))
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
	t.Parallel()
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
	t.Parallel()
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

func TestOwnerPolicy(t *testing.T) {
	t.Parallel()
	const server = "com.ibudo.app.terminal-server"
	for _, test := range []struct {
		name     string
		self     selfInfo
		mode     ownerMode
		hardened bool
	}{
		{"signature read failure", selfInfo{identifier: server, team: "ABCDE12345"}, ownerRefuse, false},
		{"ad hoc keeps containment", selfInfo{ok: true, identifier: server}, ownerLegacy, false},
		{"unsigned keeps containment", selfInfo{ok: true}, ownerLegacy, false},
		{"team without suffix", selfInfo{ok: true, identifier: "com.ibudo.app", team: "ABCDE12345"}, ownerRefuse, false},
		{"suffix only", selfInfo{ok: true, identifier: serverIdentifierSuffix, team: "ABCDE12345"}, ownerRefuse, false},
		{"unsafe identifier", selfInfo{ok: true, identifier: `com.ibudo"x.terminal-server`, team: "ABCDE12345"}, ownerRefuse, false},
		{"unsafe team", selfInfo{ok: true, identifier: server, team: `AB" or true`}, ownerRefuse, false},
		{"team signed hardened", selfInfo{ok: true, identifier: server, team: "ABCDE12345", hardening: true}, ownerSigned, true},
		{"team signed not hardened", selfInfo{ok: true, identifier: server, team: "ABCDE12345"}, ownerSigned, false},
	} {
		t.Run(test.name, func(t *testing.T) {
			t.Parallel()
			policy := buildOwnerPolicy(test.self)
			t.Cleanup(func() { releaseRequirement(policy.requirement) })
			if policy.mode != test.mode || policy.hardened != test.hardened {
				t.Fatalf("mode=%v hardened=%v want %v %v", policy.mode, policy.hardened, test.mode, test.hardened)
			}
			if (policy.requirement != 0) != (test.mode == ownerSigned) {
				t.Fatalf("requirement compiled=%v for mode %v", policy.requirement != 0, policy.mode)
			}
		})
	}
	if got := ownerRequirementText("com.ibudo.app", "ABCDE12345"); got != `identifier "com.ibudo.app" and anchor apple generic and certificate leaf[subject.OU] = "ABCDE12345"` {
		t.Fatalf("requirement text %q", got)
	}
}

func TestOwnerHardeningMarker(t *testing.T) {
	t.Parallel()
	wrap := func(body string) []byte {
		return []byte(`<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>` + body + `</dict></plist>`)
	}
	const key = "<key>IbudoOwnerRequiresHardenedRuntime</key>"
	for _, test := range []struct {
		name     string
		plist    []byte
		required bool
	}{
		{"explicit false", wrap(key + "<false/>"), false},
		{"true", wrap(key + "<true/>"), true},
		{"absent", wrap("<key>CFBundleVersion</key><string>1</string>"), true},
		{"string false", wrap(key + "<string>false</string>"), true},
		{"integer zero", wrap(key + "<integer>0</integer>"), true},
		{"malformed", []byte("not a plist"), true},
		{"empty", nil, true},
	} {
		if got := hardeningRequiredFromPlist(test.plist); got != test.required {
			t.Errorf("%s: required=%v want %v", test.name, got, test.required)
		}
	}
}

func TestSelfSignature(t *testing.T) {
	t.Parallel()
	identifier, team, hash, ok := selfSignature()
	if !ok || identifier == "" || hash == "" {
		t.Fatalf("identifier=%q hash=%q", identifier, hash)
	}
	if team != "" {
		t.Skipf("test binary has Team ID %q; ad hoc expectation does not apply", team)
	}
}

// servePeer runs client against a fresh socket and returns check's verdict on its connection.
func servePeer(t *testing.T, client string, check func(net.Conn) bool) bool {
	t.Helper()
	socket := filepath.Join(shortTempDir(t), "s")
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: socket, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	listener.SetDeadline(time.Now().Add(10 * time.Second))
	command := exec.Command(client, socket)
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
	allowed := check(conn)
	if _, err = conn.Write([]byte{1}); err != nil {
		t.Fatal(err)
	}
	if err = command.Wait(); err != nil {
		t.Fatal(err)
	}
	return allowed
}

// shortTempDir exists because t.TempDir paths can exceed the Unix socket path limit.
func shortTempDir(t *testing.T) string {
	t.Helper()
	directory, err := os.MkdirTemp("", "ip-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(directory) })
	return directory
}

// The C peer client is compiled once and shared while any test uses it. The last user removes it.
var peerClient struct {
	sync.Mutex
	users     int
	directory string
}

func buildPeerClient(t *testing.T) string {
	t.Helper()
	peerClient.Lock()
	defer peerClient.Unlock()
	if peerClient.users == 0 {
		clang, err := exec.LookPath("clang")
		if err != nil {
			t.Skip("clang is not available")
		}
		directory, err := os.MkdirTemp("", "ip-client-")
		if err != nil {
			t.Fatal(err)
		}
		if output, err := exec.Command(clang, "-o", filepath.Join(directory, "client"), filepath.Join("testdata", "peer_client.c")).CombinedOutput(); err != nil {
			os.RemoveAll(directory)
			t.Fatalf("build peer client: %v %s", err, output)
		}
		peerClient.directory = directory
	}
	peerClient.users++
	t.Cleanup(func() {
		peerClient.Lock()
		defer peerClient.Unlock()
		if peerClient.users--; peerClient.users == 0 {
			os.RemoveAll(peerClient.directory)
		}
	})
	return filepath.Join(peerClient.directory, "client")
}

func runTool(timeout time.Duration, name string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	output, err := exec.CommandContext(ctx, name, args...).CombinedOutput()
	return string(output), err
}

// signPeerCopy copies client and signs the copy. A signing failure skips: it means the
// identity cannot sign here without a prompt.
func signPeerCopy(t *testing.T, directory, name, client, identity, identifier string, runtime bool, entitlements string) string {
	t.Helper()
	path, err := signPeerCopyWith(directory, name, client, identity, identifier, runtime, entitlements)
	if err != nil {
		t.Skipf("codesign with identity %s failed: %v", identity, err)
	}
	return path
}

func signPeerCopyWith(directory, name, client, identity, identifier string, runtime bool, entitlements string) (string, error) {
	path := filepath.Join(directory, name)
	data, err := os.ReadFile(client)
	if err != nil {
		return "", err
	}
	if err = os.WriteFile(path, data, 0700); err != nil {
		return "", err
	}
	args := []string{"--force", "--sign", identity, "--identifier", identifier}
	if runtime {
		args = append(args, "--options", "runtime")
	}
	if entitlements != "" {
		file := path + ".entitlements"
		plist := `<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>` + entitlements + `</key><true/></dict></plist>`
		if err = os.WriteFile(file, []byte(plist), 0600); err != nil {
			return "", err
		}
		args = append(args, "--entitlements", file)
	}
	if output, err := runTool(15*time.Second, "/usr/bin/codesign", append(args, path)...); err != nil {
		return "", fmt.Errorf("%w: %s", err, output)
	}
	return path, nil
}

var (
	identityLine = regexp.MustCompile(`^\s*\d+\)\s+([0-9A-F]{40})\s`)
	teamLine     = regexp.MustCompile(`(?m)^TeamIdentifier=(\w+)$`)
)

// Tests that sign with a real identity run team-signed code, which macOS blocks with a
// "Malware Blocked" dialog when the certificate is revoked. They are opt-in.
const signedOwnerOptIn = "IBUDO_SIGNED_OWNER_ACCEPTANCE"

func requireSignedOwnerOptIn(t *testing.T) {
	t.Helper()
	if os.Getenv(signedOwnerOptIn) != "1" {
		t.Skipf("set %s=1 to sign with the developer identity (needs network for the revocation check)", signedOwnerOptIn)
	}
}

// certificatePEMs maps SHA-1 (upper-case hex) to its PEM from `security find-certificate -a -Z -p`.
func certificatePEMs(output string) map[string]string {
	pems := map[string]string{}
	var hash string
	var pem strings.Builder
	for _, line := range strings.Split(output, "\n") {
		switch {
		case strings.HasPrefix(line, "SHA-1 hash: "):
			hash = strings.TrimSpace(strings.TrimPrefix(line, "SHA-1 hash: "))
		case strings.HasPrefix(line, "-----BEGIN CERTIFICATE-----"):
			pem.Reset()
			pem.WriteString(line + "\n")
		case pem.Len() > 0:
			pem.WriteString(line + "\n")
			if strings.HasPrefix(line, "-----END CERTIFICATE-----") {
				if _, seen := pems[hash]; !seen && hash != "" {
					pems[hash] = pem.String()
				}
				pem.Reset()
			}
		}
	}
	return pems
}

// usableIdentity returns the SHA-1 of the first identity that is not revoked locally and
// passes the online revocation check, and its Team ID. Nothing it signs is executed.
// It skips the test when there is none.
func usableIdentity(t *testing.T, client string) (string, string) {
	t.Helper()
	identities, err := runTool(10*time.Second, "/usr/bin/security", "find-identity", "-v", "-p", "codesigning")
	if err != nil {
		t.Skipf("cannot list signing identities: %v", err)
	}
	certificates, err := runTool(10*time.Second, "/usr/bin/security", "find-certificate", "-a", "-Z", "-p")
	if err != nil {
		t.Skipf("cannot list certificates: %v", err)
	}
	pems := certificatePEMs(certificates)
	directory := t.TempDir()
	for _, line := range strings.Split(identities, "\n") {
		match := identityLine.FindStringSubmatch(line)
		if match == nil || strings.Contains(line, "CSSMERR_TP_CERT_REVOKED") || pems[match[1]] == "" {
			continue
		}
		pemPath := filepath.Join(directory, match[1]+".pem")
		if os.WriteFile(pemPath, []byte(pems[match[1]]), 0600) != nil {
			continue
		}
		if _, err := runTool(15*time.Second, "/usr/bin/security", "verify-cert", "-c", pemPath, "-p", "codeSign", "-R", "ocsp"); err != nil {
			continue
		}
		probe, err := signPeerCopyWith(directory, "probe-"+match[1], client, match[1], "com.test.probe", false, "")
		if err != nil {
			continue
		}
		info, _ := runTool(10*time.Second, "/usr/bin/codesign", "-dvv", probe)
		if m := teamLine.FindStringSubmatch(info); m != nil {
			t.Logf("signing identity %s team %s", match[1], m[1])
			return match[1], m[1]
		}
	}
	t.Skip("no code signing identity with a Team ID passes the online revocation check")
	return "", ""
}

func TestHostPeerSignedOwnerAdHocCallerRefused(t *testing.T) {
	t.Parallel()
	directory := shortTempDir(t)
	caller := signPeerCopy(t, directory, "caller", buildPeerClient(t), "-", "com.test.owner", false, "")
	requirement := compileOwnerRequirement("com.test.owner", "ABCDE12345")
	if requirement == 0 {
		t.Fatal("requirement did not compile")
	}
	t.Cleanup(func() { releaseRequirement(requirement) })
	for _, hardened := range []bool{true, false} {
		if servePeer(t, caller, func(conn net.Conn) bool { return verifySignedPeer(conn, requirement, hardened) }) {
			t.Errorf("ad hoc caller accepted with hardened=%v", hardened)
		}
	}
}

// Ad hoc callers satisfy an identifier-only requirement, so the hardening rules run without a real identity.
func TestHostPeerHardeningRules(t *testing.T) {
	t.Parallel()
	directory := shortTempDir(t)
	client := buildPeerClient(t)
	const appID = "com.test.owner"
	requirement := compileRequirement(`identifier "` + appID + `"`)
	if requirement == 0 {
		t.Fatal("requirement did not compile")
	}
	t.Cleanup(func() { releaseRequirement(requirement) })
	for _, test := range []struct {
		name        string
		identifier  string
		runtime     bool
		entitlement string
		hardened    bool
		allowed     bool
	}{
		{"runtime when required", appID, true, "", true, true},
		{"no runtime when required", appID, false, "", true, false},
		{"get-task-allow when required", appID, true, "com.apple.security.get-task-allow", true, false},
		{"no runtime when not required", appID, false, "", false, true},
		{"other identifier", "com.test.other", true, "", true, false},
	} {
		t.Run(test.name, func(t *testing.T) {
			t.Parallel()
			caller := signPeerCopy(t, directory, strings.ReplaceAll(test.name, " ", "-"), client, "-", test.identifier, test.runtime, test.entitlement)
			allowed := servePeer(t, caller, func(conn net.Conn) bool { return verifySignedPeer(conn, requirement, test.hardened) })
			if allowed != test.allowed {
				t.Errorf("accepted=%v want %v", allowed, test.allowed)
			}
		})
	}
}

func TestHostPeerSignedOwner(t *testing.T) {
	requireSignedOwnerOptIn(t)
	t.Parallel()
	directory := shortTempDir(t)
	client := buildPeerClient(t)
	identity, team := usableIdentity(t, client)
	const appID = "com.test.owner"
	for _, test := range []struct {
		name         string
		identifier   string
		expectedTeam string
		runtime      bool
		entitlement  string
		hardened     bool
		allowed      bool
	}{
		{"right identifier and team", appID, team, true, "", true, true},
		{"wrong identifier", "com.test.other", team, true, "", true, false},
		{"different expected team", appID, "ZZZZZZZZZZ", true, "", true, false},
		{"not hardened when required", appID, team, false, "", true, false},
		{"not hardened when not required", appID, team, false, "", false, true},
		{"get-task-allow when required", appID, team, true, "com.apple.security.get-task-allow", true, false},
		{"get-task-allow when not required", appID, team, true, "com.apple.security.get-task-allow", false, true},
	} {
		t.Run(test.name, func(t *testing.T) {
			t.Parallel()
			caller := signPeerCopy(t, directory, strings.ReplaceAll(test.name, " ", "-"), client, identity, test.identifier, test.runtime, test.entitlement)
			requirement := compileOwnerRequirement(appID, test.expectedTeam)
			if requirement == 0 {
				t.Fatal("requirement did not compile")
			}
			t.Cleanup(func() { releaseRequirement(requirement) })
			allowed := servePeer(t, caller, func(conn net.Conn) bool { return verifySignedPeer(conn, requirement, test.hardened) })
			if allowed != test.allowed {
				t.Errorf("accepted=%v want %v", allowed, test.allowed)
			}
		})
	}
}
