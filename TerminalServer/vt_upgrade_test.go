//go:build darwin && vt_upgrade

package main

import (
	"bytes"
	"strconv"
	"syscall"
	"testing"
	"time"
)

// Run each workload in a fresh test process so its peak RSS has a clean baseline.
func TestVTUpgradeScrollback(t *testing.T) {
	e := newVTUpgradeEmulator(t)
	line := []byte("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ\r\n")
	chunk := bytes.Repeat(line, 1024)
	e.write([]byte("oldest-marker\r\n"))
	const writes = 4096
	before := vtUpgradePeakRSS(t)
	start := time.Now()
	for i := 0; i < writes; i++ {
		e.write(chunk)
	}
	elapsed := time.Since(start)
	after := vtUpgradePeakRSS(t)
	e.write([]byte("latest-marker"))
	snapshot, err := e.snapshot()
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(snapshot, []byte("oldest-marker")) || !bytes.Contains(snapshot, []byte("latest-marker")) {
		t.Fatal("snapshot did not preserve just the recent output")
	}
	t.Logf("mib_per_second=%.3f peak_rss_growth_bytes=%d peak_rss_bytes=%d",
		float64(writes*len(chunk))/(1<<20)/elapsed.Seconds(), after-before, after)
}

func TestVTUpgradeResize(t *testing.T) {
	e := newVTUpgradeEmulator(t)
	chunk := bytes.Repeat([]byte("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ\r\n"), 256)
	e.write(chunk)
	sizes := [][2]int{{132, 32}, {60, 48}, {100, 15}, {80, 24}}
	positions := make([][]byte, len(sizes))
	for i, size := range sizes {
		positions[i] = []byte("\x1b[" + strconv.Itoa(size[1]) + ";" + strconv.Itoa(size[0]) + "H")
	}
	const cycles = 500
	before := vtUpgradePeakRSS(t)
	start := time.Now()
	for i := 0; i < cycles; i++ {
		for j, size := range sizes {
			e.resize(size[0], size[1], 8, 16)
			e.write(positions[j])
			if x, y := e.cursorPosition(); int(x) != size[0]-1 || int(y) != size[1]-1 {
				t.Fatalf("resize to %dx%d left bottom-right cursor at (%d,%d)", size[0], size[1], x, y)
			}
			e.write(chunk)
		}
	}
	elapsed := time.Since(start)
	after := vtUpgradePeakRSS(t)
	t.Logf("resizes_per_second=%.3f peak_rss_growth_bytes=%d peak_rss_bytes=%d",
		float64(cycles*len(sizes))/elapsed.Seconds(), after-before, after)
}

func TestVTUpgradeResizePullsHistory(t *testing.T) {
	e, err := newEmulator(5, 2, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer e.close()
	e.write([]byte("1A\r\n2B\r\n3C\r\n"))
	e.resize(4, 4, 8, 16)
	visible, err := e.visibleText()
	if err != nil {
		t.Fatal(err)
	}
	if got := bytes.Join(bytes.Fields(visible), []byte(" ")); !bytes.Equal(got, []byte("1A 2B 3C")) {
		t.Fatalf("resized viewport = %q, want all three lines", visible)
	}
}

func newVTUpgradeEmulator(t *testing.T) *emulator {
	t.Helper()
	lines := uint64(100)
	e, err := newEmulatorWithScrollback(80, 24, -1, ^uint64(0), &lines)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(e.close)
	return e
}

func vtUpgradePeakRSS(t *testing.T) int64 {
	t.Helper()
	var usage syscall.Rusage
	if err := syscall.Getrusage(syscall.RUSAGE_SELF, &usage); err != nil {
		t.Fatal(err)
	}
	// Darwin reports ru_maxrss in bytes.
	return usage.Maxrss
}
