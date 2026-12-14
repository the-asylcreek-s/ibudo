package server

import (
	"slices"
	"testing"
	"time"

	"ibudo-terminal-server/internal/vt"
)

// An owner resize reflows the client's screen before the server's. Only output
// that crossed between the two moments can leave the screens different.
func TestOwnerResizeRepairNeedsRacingOutput(t *testing.T) {
	const output = 5
	sequence := func(n uint64) *uint64 { return &n }
	tests := []struct {
		name         string
		requests     []*uint64
		outputAfter  bool
		ownerRepairs bool
	}{
		{"no output after the client resized", []*uint64{sequence(output)}, false, false},
		{"output after the apply is parsed at the new size by both", []*uint64{sequence(output)}, true, false},
		{"output after the client resized", []*uint64{sequence(output - 2)}, false, true},
		{"client without a sequence", []*uint64{nil}, false, true},
		{"burst keeps the earliest sequence", []*uint64{sequence(output - 2), sequence(output)}, false, true},
		{"burst with an unreported sequence", []*uint64{sequence(output), nil}, false, true},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			quietPeriod := resizeQuietPeriod
			resizeQuietPeriod = 100 * time.Millisecond
			t.Cleanup(func() { resizeQuietPeriod = quietPeriod })
			emu, err := vt.New(52, 12, -1)
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(emu.Close)
			owner := &viewer{out: make(chan *event, 8)}
			follower := &viewer{out: make(chan *event, 8)}
			term := &terminal{
				cols: 52, rows: 12, sequence: output, emu: emu, sizeOwner: owner,
				viewers: map[*viewer]bool{owner: true, follower: true},
			}

			for _, outputSequence := range test.requests {
				term.mu.Lock()
				term.requestResize(owner, request{Cols: 40, Rows: 12, OutputSequence: outputSequence})
				term.mu.Unlock()
			}
			select {
			case status := <-owner.out:
				if status.Type != "status" {
					t.Fatalf("first owner event = %s, want status", status.Type)
				}
			case <-time.After(5 * time.Second):
				t.Fatal("resize was not applied")
			}
			if test.outputAfter {
				term.mu.Lock()
				term.sequence++
				term.mu.Unlock()
			}
			term.mu.Lock()
			term.sendResizeSnapshot(owner, request{ResizeSnapshotID: "repair", Cols: 40, Rows: 12})
			term.mu.Unlock()

			if got := len(owner.out) == 1; got != test.ownerRepairs {
				t.Fatalf("owner received a repair = %t, want %t", got, test.ownerRepairs)
			}
			if test.ownerRepairs {
				snapshot := <-owner.out
				if snapshot.Type != "snapshot" || snapshot.ResizeSnapshotID != "repair" ||
					snapshot.SizeOwner == nil || !*snapshot.SizeOwner {
					t.Fatalf("owner repair = %+v", snapshot)
				}
			}
			var followerEvents []string
			for len(follower.out) > 0 {
				followerEvents = append(followerEvents, (<-follower.out).Type)
			}
			if want := []string{"status", "snapshot"}; !slices.Equal(followerEvents, want) {
				t.Fatalf("follower events = %v, want %v", followerEvents, want)
			}
		})
	}
}

func TestOwnerResizeRepairIsSkippedWithoutFollowers(t *testing.T) {
	t.Parallel()
	emu, err := vt.New(52, 12, -1)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(emu.Close)
	owner := &viewer{out: make(chan *event, 8)}
	term := &terminal{
		cols: 40, rows: 12, emu: emu, sizeOwner: owner, viewers: map[*viewer]bool{owner: true},
	}
	term.mu.Lock()
	defer term.mu.Unlock()
	term.sendResizeSnapshot(owner, request{ResizeSnapshotID: "repair", Cols: 40, Rows: 12})
	if len(owner.out) != 0 {
		t.Fatalf("owner received %d events without racing output", len(owner.out))
	}
}

// A burst that leaves the grid and comes back applies as no change, yet the
// viewer's parser went through the other grid.
func TestOwnerResizeBounceIsRepaired(t *testing.T) {
	tests := []struct {
		name         string
		columns      []int
		outputAfter  bool
		ownerRepairs bool
	}{
		{"bounce without output", []int{40, 52}, false, true},
		{"bounce with output", []int{40, 52}, true, true},
		{"unchanged grid", []int{52}, false, false},
		{"repeated unchanged grid", []int{52, 52}, false, false},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			quietPeriod := resizeQuietPeriod
			resizeQuietPeriod = 100 * time.Millisecond
			t.Cleanup(func() { resizeQuietPeriod = quietPeriod })
			emu, err := vt.New(52, 12, -1)
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(emu.Close)
			owner := &viewer{out: make(chan *event, 8)}
			term := &terminal{
				cols: 52, rows: 12, sequence: 5, emu: emu, sizeOwner: owner,
				viewers: map[*viewer]bool{owner: true},
			}
			reported := uint64(5)
			for _, columns := range test.columns {
				term.mu.Lock()
				term.requestResize(owner, request{Cols: columns, Rows: 12, OutputSequence: &reported})
				term.mu.Unlock()
			}
			select {
			case <-owner.out:
			case <-time.After(5 * time.Second):
				t.Fatal("resize was not applied")
			}
			if test.outputAfter {
				term.mu.Lock()
				term.sequence++
				term.mu.Unlock()
			}
			term.mu.Lock()
			term.sendResizeSnapshot(owner, request{ResizeSnapshotID: "repair", Cols: 52, Rows: 12})
			term.mu.Unlock()
			if got := len(owner.out) == 1; got != test.ownerRepairs {
				t.Fatalf("owner received a repair = %t, want %t", got, test.ownerRepairs)
			}
		})
	}
}
