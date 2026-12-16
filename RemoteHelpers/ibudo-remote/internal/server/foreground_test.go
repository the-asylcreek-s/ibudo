package server

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"sync"
	"testing"
	"time"

	"ibudo-remote/foreground"
	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotecwd"
	"ibudo-remote/procinfo"
)

var foregroundAnchorMarker = regexp.MustCompile(`ANCHOR=(\d+)`)

func TestControlForegroundReportsTheRegisteredPaneForeground(t *testing.T) {
	t.Parallel()
	if _, err := exec.LookPath("python3"); err != nil {
		t.Skip("python3 unavailable")
	}
	base, err := os.MkdirTemp("/tmp", "ibudo-fg-server-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	home := t.TempDir()
	inputReader, inputWriter := io.Pipe()
	outputReader, outputWriter := io.Pipe()
	ready := make(chan string, 1)
	done := make(chan error, 1)
	recorder := &foregroundRecorder{}
	go func() {
		done <- Serve(outputWriter, inputReader, Options{Transport: protocol.Primary, Platform: "darwin-arm64", BuildDigest: fmt.Sprintf("%064d", 1), IngressBase: base, RemoteCWDNamespace: remotecwd.DefaultNamespace(home), IngressReady: func(path string) { ready <- path }, ForegroundDiscoverers: []foreground.Discoverer{recorder}})
	}()
	writeClientHello(t, inputWriter)
	stdio := bufio.NewReader(outputReader)
	if _, err := stdio.ReadBytes('\n'); err != nil {
		t.Fatal(err)
	}
	<-ready
	requests := 0
	request := func(payload string) protocol.Frame {
		t.Helper()
		requests++
		line, _ := protocol.EncodeFrameLine(protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: "fg-" + strconv.Itoa(requests), Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(payload)})
		if _, err := inputWriter.Write(line); err != nil {
			t.Fatal(err)
		}
		responseLine, err := stdio.ReadBytes('\n')
		if err != nil {
			t.Fatal(err)
		}
		response, err := protocol.DecodeFrameLine(responseLine, protocol.Primary)
		if err != nil {
			t.Fatal(err)
		}
		return response
	}
	channel := "v1.AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8.ICEiIyQlJicoKSorLC0uLw"
	locator := "202122232425262728292a2b2c2d2e2f"
	if response := request(`{"method":"control.configure_remote_cwd","channel":"` + channel + `"}`); response.MessageKind != protocol.ResponseKind {
		t.Fatalf("configure: %s", response.Payload)
	}
	query := `{"method":"control.foreground","locator":"` + locator + `"}`
	if response := request(query); response.MessageKind != protocol.ErrorKind || string(response.Payload) != `{"code":"no_anchor"}` {
		t.Fatalf("before registration: %s", response.Payload)
	}
	if response := request(`{"method":"control.foreground","locator":"nope"}`); response.MessageKind != protocol.ErrorKind || string(response.Payload) != `{"code":"no_anchor"}` {
		t.Fatalf("bad locator: %s", response.Payload)
	}
	if response := request(`{"method":"control.foreground"}`); response.MessageKind != protocol.ErrorKind || string(response.Payload) != `{"code":"no_anchor"}` {
		t.Fatalf("missing locator: %s", response.Payload)
	}

	shell := exec.Command("python3", "-c", ptySpawn, "bash", "--noprofile", "--norc", "-i")
	shell.Env = []string{"HOME=" + home, "PATH=" + os.Getenv("PATH"), "TERM=dumb"}
	input, _ := shell.StdinPipe()
	output, _ := shell.StdoutPipe()
	if err := shell.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { input.Close(); shell.Process.Kill(); shell.Wait() }()
	pids := make(chan int, 1)
	go func() {
		scanner := bufio.NewScanner(output)
		for scanner.Scan() {
			if match := foregroundAnchorMarker.FindStringSubmatch(scanner.Text()); match != nil {
				pid, _ := strconv.Atoi(match[1])
				select {
				case pids <- pid:
				default:
				}
			}
		}
	}()
	input.Write([]byte("echo ANCHOR=$$\n"))
	var shellPID int
	select {
	case shellPID = <-pids:
	case <-time.After(10 * time.Second):
		t.Fatal("shell did not report its pid")
	}
	if err := remotecwd.RegisterAnchor(home, locator, shellPID, time.Now().Add(5*time.Second)); err != nil {
		t.Fatal(err)
	}
	foregroundOf := func() (remotecwd.ForegroundProcess, protocol.Frame) {
		response := request(query)
		var body struct {
			Status     string                      `json:"status"`
			Foreground remotecwd.ForegroundProcess `json:"foreground"`
		}
		if response.MessageKind == protocol.ResponseKind {
			if err := json.Unmarshal(response.Payload, &body); err != nil || body.Status != "ok" {
				t.Fatalf("response %s: %v", response.Payload, err)
			}
		}
		return body.Foreground, response
	}
	if got, response := foregroundOf(); got.PID != shellPID {
		t.Fatalf("idle prompt: %s", response.Payload)
	}
	// The earlier no_anchor refusals did not reach the tool discoverers.
	if calls := recorder.calls(); len(calls) != 1 || calls[0].PGID != shellPID || !slices.ContainsFunc(calls[0].Members, func(p foreground.Process) bool { return p.PID == shellPID }) {
		t.Fatalf("idle prompt discoverer calls = %+v", recorder.calls())
	}
	// No reporter exists, so the kernel directory of the shell in front is the fallback.
	startDirectory, err := filepath.EvalSymlinks(mustGetwd(t))
	if err != nil {
		t.Fatal(err)
	}
	if got, response := foregroundOf(); !sameDirectory(got.CWD, startDirectory) {
		t.Fatalf("idle prompt cwd: %s", response.Payload)
	}
	subdirectory := t.TempDir()
	input.Write([]byte("cd " + subdirectory + " && bash --noprofile --norc -i\n"))
	for deadline := time.Now().Add(10 * time.Second); ; {
		got, response := foregroundOf()
		if got.PID != 0 && got.PID != shellPID {
			if !sameDirectory(got.CWD, subdirectory) {
				t.Fatalf("subshell cwd: %s", response.Payload)
			}
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("subshell never became foreground: %s", response.Payload)
		}
		time.Sleep(3 * time.Millisecond)
	}
	input.Write([]byte("exit\n"))
	for deadline := time.Now().Add(10 * time.Second); ; {
		got, response := foregroundOf()
		if got.PID == shellPID {
			// The anchored shell is in front again, now in the directory it moved to.
			if !sameDirectory(got.CWD, subdirectory) {
				t.Fatalf("back at the anchored shell: %s", response.Payload)
			}
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("anchored shell never returned: %s", response.Payload)
		}
		time.Sleep(3 * time.Millisecond)
	}
	input.Write([]byte("sleep 30\n"))
	deadline := time.Now().Add(10 * time.Second)
	for {
		got, response := foregroundOf()
		// Between fork and exec the job is still a bash child of the shell.
		forking := filepath.Base(got.Executable) == "bash" && got.PPID == shellPID
		if got.PID != 0 && got.PID != shellPID && !forking {
			if filepath.Base(got.Executable) != "sleep" || got.PPID != shellPID {
				t.Fatalf("foreground %s", response.Payload)
			}
			// A command that is not a shell leaves the directory to the anchored shell.
			if !sameDirectory(got.CWD, subdirectory) {
				t.Fatalf("command in front cwd: %s", response.Payload)
			}
			if info, err := procinfo.Read(got.PID); err != nil || info.TPGID != got.PGID {
				t.Fatalf("not the terminal foreground group: %+v %v", info, err)
			}
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("sleep never became foreground: %s", response.Payload)
		}
		time.Sleep(3 * time.Millisecond)
	}
	shutdownPrimary(t, inputWriter, stdio)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func mustGetwd(t *testing.T) string {
	t.Helper()
	directory, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	return directory
}

// sameDirectory compares after resolving symlinks, as /tmp is one on macOS.
func sameDirectory(got, want string) bool {
	gotResolved, gotErr := filepath.EvalSymlinks(got)
	wantResolved, wantErr := filepath.EvalSymlinks(want)
	return got != "" && gotErr == nil && wantErr == nil && gotResolved == wantResolved
}

type foregroundRecorder struct {
	mu  sync.Mutex
	got []foreground.Identity
}

func (r *foregroundRecorder) Foreground(i foreground.Identity) {
	r.mu.Lock()
	r.got = append(r.got, i)
	r.mu.Unlock()
}

func (r *foregroundRecorder) calls() []foreground.Identity {
	r.mu.Lock()
	defer r.mu.Unlock()
	return slices.Clone(r.got)
}
