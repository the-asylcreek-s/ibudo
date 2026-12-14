package server

import (
	"bytes"
	"testing"

	"ibudo-terminal-server/internal/vt"
)

func TestRemoteOwnerResizeReplay(t *testing.T) {
	const rows = 12
	const clear = "\x1b[0m\x1b[27m\x1b[24m\x1b[J"
	const prompt = "\x1b]133;A;cl=line;redraw=1\a┌──(user㉿host)-[/a/long/path/to/project]\r\n\x1b]133;P;k=s\a└─$ \x1b]133;B\a\x1b[K"
	create := func() *vt.Emulator {
		e, err := vt.New(52, rows, -1)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(e.Close)
		e.Write([]byte("previous output\r\n" + prompt + "\x1b[42CRIGHT\x1b[47D"))
		return e
	}
	server, owner, follower := create(), create(), create()
	oldWidthRedraw := []byte("\r\r\x1b[A" + clear + prompt + "\x1b[42CRIGHT\x1b[47D")
	newWidthRedraw := []byte("\r\r\x1b[A" + clear + prompt + "\x1b[15CRIGHT\x1b[20D")

	// The host-managed surface acknowledges the new grid before asking the
	// server to resize. Old output can already be in the viewer's queue.
	owner.Resize(25, rows, 0, 0)
	owner.Write(oldWidthRedraw)
	server.Write(oldWidthRedraw)
	server.Resize(25, rows, 0, 0)
	server.Write(newWidthRedraw)
	owner.Write(newWidthRedraw)
	// The follower reaches the new grid on a status event while output is queued.
	follower.Resize(25, rows, 0, 0)
	follower.Write(oldWidthRedraw)
	follower.Write(newWidthRedraw)

	ownerViewer := &viewer{out: make(chan *event, 1)}
	followerViewer := &viewer{out: make(chan *event, 1)}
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
	term.sendResizeSnapshot(ownerViewer, repair)
	server.Write([]byte("ls"))
	want, err := server.ActiveText()
	if err != nil {
		t.Fatal(err)
	}
	for _, test := range []struct {
		name      string
		viewer    *viewer
		emu       *vt.Emulator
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
				test.emu.Write(snapshot.Data)
			default:
				t.Fatal("did not receive the repair snapshot")
			}
			test.emu.Write([]byte("ls"))
			got, err := test.emu.ActiveText()
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(got, want) {
				t.Fatalf("viewer = %q, server = %q", got, want)
			}
		})
	}
}
