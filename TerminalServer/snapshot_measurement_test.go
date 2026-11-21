package main

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"testing"
	"time"

	"github.com/creack/pty"
)

func TestSnapshotMeasurement(t *testing.T) {
	if os.Getenv("IBUDO_BENCH") != "1" {
		t.Skip("set IBUDO_BENCH=1")
	}
	for _, limit := range []uint64{defaultScrollbackLimit, 512 * measurementMiB, 768 * measurementMiB} {
		t.Run(fmt.Sprint(limit), func(t *testing.T) {
			measureSnapshot(t, limit)
		})
	}
}

type snapshotWireCounter struct{ bytes int }

func (c *snapshotWireCounter) Write(p []byte) (int, error) {
	c.bytes += len(p)
	return len(p), nil
}

func measureSnapshot(t *testing.T, limit uint64) {
	t.Helper()
	term := &terminal{id: "snapshot-measurement", cols: 100, rows: 30, emu: measurementEmulator(t, limit)}
	block := bytes.ReplaceAll(measurementText(), []byte("\n"), []byte("\r\n"))
	oldest := []byte("oldest-line-should-be-evicted")
	term.emu.write(append(bytes.Clone(oldest), '\r', '\n'))
	for range int(limit/4) / len(block) {
		term.emu.write(block)
	}
	first, err := term.emu.snapshot()
	if err != nil {
		t.Fatal(err)
	}
	firstLen := len(first)
	if bytes.Contains(first, oldest) {
		t.Fatal("initial history has not reached its eviction limit")
	}
	first = nil
	for range int(limit/16) / len(block) {
		term.emu.write(block)
	}

	master, slave, err := pty.Open()
	if err != nil {
		t.Fatal(err)
	}
	defer master.Close()
	defer slave.Close()
	pending := []byte("output while snapshot holds terminal lock\n")
	if _, err := slave.Write(pending); err != nil {
		t.Fatal(err)
	}
	ready := make(chan error)
	wait := make(chan time.Duration, 1)
	term.mu.Lock()
	go func() {
		buf := make([]byte, 32768)
		n, err := io.ReadAtLeast(master, buf, len(pending)+1) // ONLCR adds one byte.
		sinceRead := time.Now()
		ready <- err
		if err == nil {
			term.mu.Lock()
			blocked := time.Since(sinceRead)
			term.emu.write(buf[:n])
			term.mu.Unlock()
			wait <- blocked
		}
	}()
	if err := <-ready; err != nil {
		term.mu.Unlock()
		t.Fatal(err)
	}
	start := time.Now()
	data, err := term.emu.snapshot()
	snapshot := term.event("snapshot", data)
	term.mu.Unlock()
	hold := time.Since(start)
	blocked := <-wait
	if err != nil {
		t.Fatal(err)
	}
	if delta := max(firstLen-len(data), len(data)-firstLen); delta > firstLen/50 {
		t.Fatalf("replay size did not stabilize after extra output: %d vs %d", firstLen, len(data))
	}
	var wire snapshotWireCounter
	if err := writeEvent(&wire, snapshot); err != nil {
		t.Fatal(err)
	}
	t.Logf("limit_bytes=%d initial_snapshot_bytes=%d raw_bytes=%d wire_bytes=%d cap_pct=%.2f snapshot_ms=%.3f pty_wait_ms=%.3f",
		limit, firstLen, len(data), wire.bytes, 100*float64(wire.bytes)/(64*measurementMiB),
		float64(hold)/float64(time.Millisecond), float64(blocked)/float64(time.Millisecond))
}
