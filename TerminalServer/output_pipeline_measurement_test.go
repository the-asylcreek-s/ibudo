package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strconv"
	"syscall"
	"testing"
	"time"

	"github.com/creack/pty"
)

const measurementMiB = 1 << 20
const measurementTrickleWrites = 160
const measurementTimestampBytes = 20

var measurementTrickle = []byte("\r\x1b[K\x1b[32mibudo%\x1b[0m git status --short\n M TerminalServer/main.go\n")

func TestOutputMeasurementTrickleChild(t *testing.T) {
	if os.Getenv("IBUDO_TRICKLE_CHILD") != "1" {
		t.Skip("PTY measurement subprocess")
	}
	for range measurementTrickleWrites {
		if _, err := fmt.Fprintf(os.Stdout, "%019d %s", time.Now().UnixNano(), measurementTrickle); err != nil {
			os.Exit(1)
		}
		time.Sleep(5 * time.Millisecond)
	}
	os.Exit(0)
}

// Model ordinary build and shell output, including Unicode, wrapping, and SGR.
func measurementText() []byte {
	var block bytes.Buffer
	for i := range 1024 {
		switch i % 5 {
		case 0:
			fmt.Fprintf(&block, "\x1b[32mPASS\x1b[0m  test_%04d /workspaces/ibudo/TerminalServer (cached) ✓\n", i)
		case 1:
			fmt.Fprintf(&block, "%04d compiling Sources/Terminal/Session.swift for arm64-apple-macosx\n", i)
		case 2:
			fmt.Fprintf(&block, "\x1b[33mwarning:\x1b[0m source %04d has a long diagnostic that wraps at the default terminal width when the rendered line reaches this path: /workspaces/ibudo/Sources\n", i)
		case 3:
			fmt.Fprintf(&block, "\x1b[36m→\x1b[0m %04d    café / 日本語 / résumé\tcompleted in 12ms\n", i)
		case 4:
			fmt.Fprintf(&block, "%04d + go test ./...\n", i)
		}
	}
	return block.Bytes()
}

func measurementCPU(t *testing.T) time.Duration {
	t.Helper()
	var usage syscall.Rusage
	if err := syscall.Getrusage(syscall.RUSAGE_SELF, &usage); err != nil {
		t.Fatal(err)
	}
	return time.Duration(usage.Utime.Nano() + usage.Stime.Nano())
}

func measurementEmulator(t *testing.T, limit uint64) *emulator {
	t.Helper()
	emu, err := newEmulatorWithScrollback(100, 30, -1, limit, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(emu.close)
	return emu
}

func TestOutputPipelineMeasurement(t *testing.T) {
	if os.Getenv("IBUDO_BENCH") != "1" {
		t.Skip("set IBUDO_BENCH=1")
	}
	const bulkBytes = 50 * measurementMiB
	const yesBytes = 4 * measurementMiB
	block := measurementText()
	mixed := bytes.Repeat(block, bulkBytes/len(block))
	path := filepath.Join(t.TempDir(), "mixed.txt")
	if err := os.WriteFile(path, mixed, 0600); err != nil {
		t.Fatal(err)
	}
	for _, workload := range []struct {
		name string
		data []byte
		args []string
	}{
		{"yes", bytes.Repeat([]byte("y\n"), yesBytes/2), []string{"/bin/sh", "-c", fmt.Sprintf("/usr/bin/yes | /usr/bin/head -c %d", yesBytes)}},
		{"cat", mixed, []string{"/bin/cat", path}},
		{"trickle", bytes.Repeat(append([]byte("0000000000000000000 "), measurementTrickle...), measurementTrickleWrites), []string{os.Args[0], "-test.run=^TestOutputMeasurementTrickleChild$"}},
	} {
		// The PTY's default ONLCR expands each newline to CRLF.
		expected := bytes.ReplaceAll(workload.data, []byte("\n"), []byte("\r\n"))
		for _, attached := range []bool{false, true} {
			t.Run(fmt.Sprintf("%s/attached=%t", workload.name, attached), func(t *testing.T) {
				measureOutput(t, workload.args, expected, attached, workload.name == "trickle")
			})
		}
	}
}

type measurementWriterResult struct {
	outputs, snapshots int
	wireBytes          int64
	outputBytes        int
	latencies          []time.Duration
	err                error
}

func measurementViewer(t *testing.T, term *terminal, trickle bool) (*viewer, <-chan measurementWriterResult) {
	t.Helper()
	fds, err := syscall.Socketpair(syscall.AF_UNIX, syscall.SOCK_STREAM, 0)
	if err != nil {
		t.Fatal(err)
	}
	writer := os.NewFile(uintptr(fds[0]), "measurement-writer")
	reader := os.NewFile(uintptr(fds[1]), "measurement-reader")
	conn, err := net.FileConn(writer)
	writer.Close()
	if err != nil {
		reader.Close()
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close(); reader.Close() })
	v := &viewer{conn: conn, out: make(chan event, viewerQueueCapacity), term: term}
	term.viewers[v] = true
	done := make(chan measurementWriterResult, 1)
	go v.writeEvents(nil)
	go func() {
		defer reader.Close()
		var result measurementWriterResult
		var pending []byte
		recordBytes := measurementTimestampBytes + len(bytes.ReplaceAll(measurementTrickle, []byte("\n"), []byte("\r\n")))
		scan := bufio.NewScanner(reader)
		scan.Buffer(make([]byte, 128<<10), snapshotFrameBudget)
		for scan.Scan() {
			received := time.Now()
			result.wireBytes += int64(len(scan.Bytes()) + 1)
			var e event
			if result.err = json.Unmarshal(scan.Bytes(), &e); result.err != nil {
				break
			}
			switch e.Type {
			case "output":
				result.outputs++
				result.outputBytes += len(e.Data)
				if !trickle {
					continue
				}
				pending = append(pending, e.Data...)
				for len(pending) >= recordBytes {
					var sent int64
					sent, result.err = strconv.ParseInt(string(pending[:measurementTimestampBytes-1]), 10, 64)
					if result.err != nil {
						done <- result
						return
					}
					result.latencies = append(result.latencies, received.Sub(time.Unix(0, sent)))
					pending = pending[recordBytes:]
				}
			case "snapshot":
				result.snapshots++
			}
		}
		if result.err == nil {
			result.err = scan.Err()
		}
		done <- result
	}()

	return v, done
}

func measureOutput(t *testing.T, args []string, expected []byte, attached, trickle bool) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, args[0], args[1:]...)
	cmd.Env = append(os.Environ(), "LC_ALL=C", "IBUDO_TRICKLE_CHILD=1")
	term := &terminal{
		id: "output-measurement", cols: 100, rows: 30,
		emu: measurementEmulator(t, defaultScrollbackLimit), viewers: make(map[*viewer]bool),
	}
	var v *viewer
	var done <-chan measurementWriterResult
	if attached {
		v, done = measurementViewer(t, term, trickle)
		defer func() {
			if v != nil {
				close(v.out)
			}
		}()
	}
	const readBytes = 32768
	buffer := make([]byte, readBytes)
	chunks := make([]int, 0, len(expected)/512+160)
	var parse time.Duration
	received := make([]byte, 0, len(expected)+65536)
	runtime.GC()
	cpuStart := measurementCPU(t)
	start := time.Now()
	master, err := pty.StartWithSize(cmd, &pty.Winsize{Rows: 30, Cols: 100})
	if err != nil {
		t.Fatal(err)
	}
	defer master.Close()
	defer func() {
		if cmd.ProcessState == nil {
			cmd.Process.Kill()
			cmd.Wait()
		}
	}()
	term.master, term.pid = master, cmd.Process.Pid
	for {
		n, err := master.Read(buffer)
		if n > 0 {
			// Mirror server.read's hot path. The measurements are inside the
			// loop so native parser time and each successful read are observable.
			term.mu.Lock()
			parseStart := time.Now()
			term.emu.write(buffer[:n])
			parse += time.Since(parseStart)
			term.sendOutput(buffer[:n])
			term.mu.Unlock()
			chunks = append(chunks, n)
			received = append(received, buffer[:n]...)
		}
		if err != nil {
			if err != io.EOF && !errors.Is(err, syscall.EIO) {
				t.Fatal(err)
			}
			break
		}
	}
	var wire measurementWriterResult
	if err := cmd.Wait(); err != nil {
		t.Fatal(err)
	}
	if attached {
		// Wait for the writer with an explicit channel close.
		// The drain is included in wall time and process CPU.
		close(v.out)
		v = nil
		wire = <-done
		if wire.err != nil || wire.outputs == 0 || (wire.outputBytes != len(received) && wire.snapshots == 0) {
			t.Fatalf("wire: %+v, generated %d events", wire, len(chunks))
		}
	}
	wall, cpu := time.Since(start), measurementCPU(t)-cpuStart
	if difference := max(len(received)-len(expected), len(expected)-len(received)); difference > len(expected)/1000 {
		t.Fatalf("PTY read %d bytes, expected about %d", len(received), len(expected))
	}
	replay := measurementEmulator(t, defaultScrollbackLimit)
	offset := 0
	replayCPUStart := measurementCPU(t)
	for _, n := range chunks {
		replay.write(received[offset : offset+n])
		offset += n
	}
	parseCPU := measurementCPU(t) - replayCPUStart
	mib := float64(offset) / measurementMiB
	sort.Ints(chunks)
	quantile := func(p int) int { return chunks[(len(chunks)-1)*p/100] }
	var p95 time.Duration
	if attached && trickle {
		if len(wire.latencies) != measurementTrickleWrites {
			t.Fatalf("got %d trickle samples", len(wire.latencies))
		}
		sort.Slice(wire.latencies, func(i, j int) bool { return wire.latencies[i] < wire.latencies[j] })
		p95 = wire.latencies[(len(wire.latencies)-1)*95/100]
	}
	histogram := [5]int{}
	for _, n := range chunks {
		switch {
		case n <= 128:
			histogram[0]++
		case n <= 1024:
			histogram[1]++
		case n <= 4096:
			histogram[2]++
		case n <= 16384:
			histogram[3]++
		default:
			histogram[4]++
		}
	}
	t.Logf("bytes=%d reads=%d events_per_MiB=%.2f read_bytes=%d/%d/%d/%d/%d histogram=%v parse_ms_per_MiB=%.3f parse_MiB_s=%.2f wall_ms=%.3f cpu_ms=%.3f cpu_core_pct=%.2f replay_cpu_ms=%.3f replay_share_pct=%.2f delivered_outputs=%d resync_snapshots=%d wire_bytes=%d delivered_frames_per_MiB=%.2f trickle_p95_us=%d",
		offset, len(chunks), float64(len(chunks))/mib, quantile(0), quantile(50), quantile(95), quantile(99), quantile(100), histogram,
		float64(parse)/float64(time.Millisecond)/mib, mib/parse.Seconds(), float64(wall)/float64(time.Millisecond), float64(cpu)/float64(time.Millisecond),
		100*float64(cpu)/float64(wall), float64(parseCPU)/float64(time.Millisecond), 100*float64(parseCPU)/float64(cpu), wire.outputs, wire.snapshots, wire.wireBytes, float64(wire.outputs)/mib, p95.Microseconds())
}

func TestOutputPipelineMeasurementEcho(t *testing.T) {
	if os.Getenv("IBUDO_BENCH") != "1" {
		t.Skip("set IBUDO_BENCH=1")
	}
	client := connectTest(t, testServer(t))
	client.send(t, request{
		Op: "attach", Backend: "ghostty", TerminalID: "echo",
		Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/cat"}},
	})
	client.kind(t, "snapshot")
	var samples []time.Duration
	for range 160 {
		time.Sleep(5 * time.Millisecond)
		start := time.Now()
		client.send(t, request{Op: "input", Data: []byte("x")})
		if e := client.kind(t, "output"); string(e.Data) != "x" {
			t.Fatalf("unexpected keystroke echo: %q", e.Data)
		}
		samples = append(samples, time.Since(start))
	}
	sort.Slice(samples, func(i, j int) bool { return samples[i] < samples[j] })
	t.Logf("echo_p95_us=%d", samples[(len(samples)-1)*95/100].Microseconds())
}
