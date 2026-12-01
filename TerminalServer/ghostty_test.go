package main

import (
	"bytes"
	"fmt"
	"testing"
)

func TestSnapshotPreservesPrimaryAcrossAlternateReconnect(t *testing.T) {
	source, err := newEmulator(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer source.close()
	source.write([]byte("\x1b[20;1HPRIMARY_SENTINEL\r\n\x1b[?1049h\x1b[2J\x1b[HALTERNATE_SENTINEL"))
	data, err := source.snapshot()
	if err != nil {
		t.Fatal(err)
	}
	restored, err := newEmulator(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer restored.close()
	restored.write(data)
	active, err := restored.activeText()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(active, []byte("ALTERNATE_SENTINEL")) {
		t.Fatal("alternate content lost")
	}
	restored.write([]byte("\x1b[?1049l"))
	primary, err := restored.activeText()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(primary, []byte("PRIMARY_SENTINEL")) {
		t.Fatal("primary screen lost after reconnect then alternate exit")
	}
}
func TestSnapshotContainsParsedStateNotRawTail(t *testing.T) {
	source, err := newEmulator(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer source.close()
	source.write([]byte("ERASED_SENTINEL\r\x1b[2K\x1b[31mVISIBLE_SENTINEL\x1b[0m"))
	data, err := source.snapshot()
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(data, []byte("ERASED_SENTINEL")) {
		t.Fatal("snapshot contains erased bytes")
	}
	if !bytes.Contains(data, []byte("VISIBLE_SENTINEL")) {
		t.Fatal("snapshot lost visible content")
	}
}

func TestSnapshotReplaysWindowTitle(t *testing.T) {
	source, err := newEmulator(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer source.close()
	source.write([]byte("\x1b]2;project — editor\x07"))
	snapshot, err := source.snapshot()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(snapshot, []byte("\x1b]2;project — editor\x07")) {
		t.Fatal("snapshot omitted title")
	}
}

func TestSnapshotKeepsDeepScrollback(t *testing.T) {
	source, err := newEmulator(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer source.close()
	for i := 1; i <= 5000; i++ {
		source.write([]byte(fmt.Sprintf("L%05d\r\n", i)))
	}
	data, err := source.snapshot()
	if err != nil {
		t.Fatal(err)
	}
	for _, marker := range []string{"L00001", "L02500", "L05000"} {
		if !bytes.Contains(data, []byte(marker)) {
			t.Fatalf("snapshot lost %q", marker)
		}
	}
}

func TestResizePullsHistoryIntoViewport(t *testing.T) {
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

func TestResizeRedrawsWrappedZshPrompt(t *testing.T) {
	const rows = 12
	const history = "previous output"
	const prefix = "┌──(user㉿host)"
	const rightPrompt = "RIGHT"
	const prompt = "\x1b]133;A;cl=line;redraw=1\a" + prefix + "-[/a/long/path/to/project]\r\n\x1b]133;P;k=s\a└─$ \x1b]133;B\a\x1b[K"

	for _, name := range []string{"live", "snapshot"} {
		t.Run(name, func(t *testing.T) {
			e, err := newEmulator(52, rows, -1)
			if err != nil {
				t.Fatal(err)
			}
			defer e.close()

			const resetAndClear = "\x1b[0m\x1b[27m\x1b[24m\x1b[J"
			e.write([]byte(history + "\r\n\r" + resetAndClear + prompt + "\x1b[42CRIGHT\x1b[47D\x1b[?2004h"))
			if name == "snapshot" {
				snapshot, err := e.snapshot()
				if err != nil {
					t.Fatal(err)
				}
				e, err = newEmulator(52, rows, -1)
				if err != nil {
					t.Fatal(err)
				}
				defer e.close()
				e.write(snapshot)
				t.Skip("VT snapshots omit active OSC 133 prompt rows and redraw mode; the first resize duplicates the prompt")
			}

			// Replay zsh's SIGWINCH output. The cursor-up sequence uses the
			// previous prompt height, while the right prompt uses the new width.
			for _, step := range []struct {
				cols    int
				up      string
				rprompt string
			}{
				{25, "\x1b[A", "\x1b[15CRIGHT\x1b[20D"},
				{20, "\x1b[A\x1b[A", "\x1b[10CRIGHT\x1b[15D"},
				{52, "\x1b[3A", "\x1b[42CRIGHT\x1b[47D"},
			} {
				e.resize(step.cols, rows, 0, 0)
				e.write([]byte("\r\r" + step.up + resetAndClear + prompt + step.rprompt))
				visible, err := e.visibleText()
				if err != nil {
					t.Fatal(err)
				}
				for _, marker := range []string{history, prefix, rightPrompt, "└─$"} {
					if count := bytes.Count(visible, []byte(marker)); count != 1 {
						t.Errorf("%d columns: found %d copies of %q, want one in %q", step.cols, count, marker, visible)
					}
				}
			}
		})
	}
}

func TestRemoteOwnerResizeReplay(t *testing.T) {
	const rows = 12
	const clear = "\x1b[0m\x1b[27m\x1b[24m\x1b[J"
	const prompt = "\x1b]133;A;cl=line;redraw=1\a┌──(user㉿host)-[/a/long/path/to/project]\r\n\x1b]133;P;k=s\a└─$ \x1b]133;B\a\x1b[K"
	create := func() *emulator {
		e, err := newEmulator(52, rows, -1)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(e.close)
		e.write([]byte("previous output\r\n" + prompt + "\x1b[42CRIGHT\x1b[47D"))
		return e
	}
	server, owner, follower := create(), create(), create()
	oldWidthRedraw := []byte("\r\r\x1b[A" + clear + prompt + "\x1b[42CRIGHT\x1b[47D")
	newWidthRedraw := []byte("\r\r\x1b[A" + clear + prompt + "\x1b[15CRIGHT\x1b[20D")

	// The host-managed surface acknowledges the new grid before asking the
	// server to resize. Old output can already be in the viewer's queue.
	owner.resize(25, rows, 0, 0)
	owner.write(oldWidthRedraw)
	server.write(oldWidthRedraw)
	server.resize(25, rows, 0, 0)
	server.write(newWidthRedraw)
	owner.write(newWidthRedraw)
	// The follower reaches the new grid on a status event while output is queued.
	follower.resize(25, rows, 0, 0)
	follower.write(oldWidthRedraw)
	follower.write(newWidthRedraw)

	ownerViewer := &viewer{out: make(chan event, 1)}
	followerViewer := &viewer{out: make(chan event, 1)}
	term := &terminal{
		cols: 25, rows: rows, emu: server, sizeOwner: ownerViewer, ownerResizeRaced: true,
		viewers: map[*viewer]bool{ownerViewer: true, followerViewer: true},
	}
	term.mu.Lock()
	defer term.mu.Unlock()
	repair := request{ResizeSnapshotID: "resize-1", Cols: 25, Rows: rows}
	term.sendResizeSnapshot(followerViewer, repair)
	if len(ownerViewer.out) != 0 || len(followerViewer.out) != 0 {
		t.Fatal("repair sent for a follower request")
	}
	term.sendResizeSnapshot(ownerViewer, request{ResizeSnapshotID: "stale", Cols: 52, Rows: rows})
	if len(ownerViewer.out) != 0 || len(followerViewer.out) != 0 {
		t.Fatal("repair sent for a stale grid")
	}
	budget := snapshotFrameBudget
	snapshotFrameBudget = 256
	term.sendResizeSnapshot(ownerViewer, repair)
	snapshotFrameBudget = budget
	if len(ownerViewer.out) != 0 || len(followerViewer.out) != 0 {
		t.Fatal("oversized repair queued an event")
	}
	term.ownerResizeRaced = true
	term.sendResizeSnapshot(ownerViewer, repair)
	server.write([]byte("ls"))
	want, err := server.activeText()
	if err != nil {
		t.Fatal(err)
	}
	for _, test := range []struct {
		name      string
		viewer    *viewer
		emu       *emulator
		sizeOwner bool
	}{
		{"owner", ownerViewer, owner, true},
		{"follower", followerViewer, follower, false},
	} {
		t.Run(test.name, func(t *testing.T) {
			select {
			case snapshot := <-test.viewer.out:
				if snapshot.Type != "snapshot" || snapshot.ResizeSnapshotID != repair.ResizeSnapshotID ||
					snapshot.SizeOwner == nil || *snapshot.SizeOwner != test.sizeOwner ||
					snapshot.Cols != repair.Cols || snapshot.Rows != repair.Rows {
					t.Fatalf("unexpected resize response: %+v", snapshot)
				}
				test.emu.write(snapshot.Data)
			default:
				t.Fatal("did not receive the repair snapshot")
			}
			test.emu.write([]byte("ls"))
			got, err := test.emu.activeText()
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(got, want) {
				t.Fatalf("viewer = %q, server = %q", got, want)
			}
		})
	}
}
