package server

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"os/exec"
	"path/filepath"
	"testing"
	"time"
)

// Keep the right prompt redraw from the IBD-186 replay. A report lets the
// clients check both the kernel grid and the cumulative SIGWINCH count.
const sizeOwnerPrompt = `
import fcntl, os, signal, struct, termios, tty

tty.setraw(0)
count = 0
def redraw(*_):
    global count
    count += 1
    cols = os.get_terminal_size(0).columns
    right = f"R{count:02}-{cols:03}"
    os.write(1, f"\r\033[2KPROMPT{count:02}\033[{cols-len(right)+1}G{right}\r".encode())

os.write(1, b"BOOTED\r\n")
os.read(0, 1)
signal.signal(signal.SIGWINCH, redraw)
os.write(1, b"READY\r\n")
while (command := os.read(0, 1)) == b"?":
    rows, cols, width, height = struct.unpack("HHHH", fcntl.ioctl(0, termios.TIOCGWINSZ, bytes(8)))
    os.write(1, f"REPORT:{cols}x{rows}:{width}x{height}:{count}\r\n".encode())
`

type sizeOwnerReply struct {
	event
	Owner *bool `json:"sizeOwner"`
}

func readSizeOwnerReply(t *testing.T, client *wireClient, kind string) sizeOwnerReply {
	t.Helper()
	client.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	for {
		var reply sizeOwnerReply
		if err := client.decoder.Decode(&reply); err != nil {
			t.Fatal(err)
		}
		switch reply.Type {
		case "error":
			t.Fatal(reply.Message)
		case kind:
			return reply
		}
	}
}

func assertSizeOwnerReply(t *testing.T, reply sizeOwnerReply, cols int, owner bool) {
	t.Helper()
	if reply.Cols != cols || reply.Rows != 8 {
		t.Fatalf("%s grid = %dx%d, want %dx8", reply.Type, reply.Cols, reply.Rows, cols)
	}
	if reply.Owner == nil || *reply.Owner != owner {
		t.Fatalf("%s sizeOwner = %v, want %t", reply.Type, reply.Owner, owner)
	}
}

func sendSizeOwnerResize(t *testing.T, client *wireClient, cols, cellWidth int, claim bool) {
	t.Helper()
	client.conn.SetWriteDeadline(time.Now().Add(5 * time.Second))
	err := client.encoder.Encode(struct {
		request
		Claim bool `json:"claim,omitempty"`
	}{request{Op: "resize", Cols: cols, Rows: 8, CellWidth: cellWidth, CellHeight: 16}, claim})
	if err != nil {
		t.Fatal(err)
	}
}

func sizeOwnerFixture(t *testing.T) (*wireClient, sizeOwnerReply, sizeOwnerReply, func(int) (*wireClient, sizeOwnerReply, sizeOwnerReply)) {
	t.Helper()
	s := testServer(t)
	python, err := exec.LookPath("python3")
	if err != nil {
		t.Fatal(err)
	}
	attach := func(cols int) (*wireClient, sizeOwnerReply, sizeOwnerReply) {
		t.Helper()
		client := connectTest(t, s)
		client.send(t, request{
			Op: "attach", Backend: "ghostty", TerminalID: "survivor",
			Cols: cols, Rows: 8, CellWidth: 8, CellHeight: 16,
			Command:     &launchCommand{Kind: "direct", Arguments: []string{python, "-I", "-S", "-c", sizeOwnerPrompt}},
			Environment: map[string]string{"HOME": filepath.Join(s.dir, "shell-home"), "PATH": "/usr/bin:/bin"},
		})
		snapshot := readSizeOwnerReply(t, client, "snapshot")
		return client, snapshot, readSizeOwnerReply(t, client, "status")
	}

	first, snapshot, status := attach(100)
	// BOOTED may arrive before or after the attach snapshot.
	if !bytes.Contains(snapshot.Data, []byte("BOOTED")) {
		first.output(t, "BOOTED")
	}
	first.send(t, request{Op: "input", Data: []byte("r")})
	first.output(t, "READY")
	return first, snapshot, status, attach
}

func assertSizeOwnerPrompt(t *testing.T, client *wireClient, cols, redraws int) {
	t.Helper()
	client.send(t, request{Op: "input", Data: []byte("?")})
	var output []byte
	client.until(t, func(e event) bool {
		if e.Type == "output" {
			output = append(output, e.Data...)
		}
		start := bytes.Index(output, []byte("REPORT:"))
		return start >= 0 && bytes.Contains(output[start:], []byte("\r\n"))
	})
	want := fmt.Sprintf("REPORT:%dx8:%dx128:%d\r\n", cols, cols*8, redraws)
	if !bytes.Contains(output, []byte(want)) {
		t.Fatalf("PTY report = %q, want %q", output, want)
	}
}

func TestSizeOwnerLayoutResizeReplay(t *testing.T) {
	t.Parallel()
	for _, scenario := range []string{"solo", "A-first", "B-first"} {
		t.Run(scenario, func(t *testing.T) {
			a, snapshot, status, attach := sizeOwnerFixture(t)
			var b *wireClient
			if scenario != "solo" {
				var bSnapshot, bStatus sizeOwnerReply
				b, bSnapshot, bStatus = attach(120)
				assertSizeOwnerReply(t, bSnapshot, 100, false)
				assertSizeOwnerReply(t, bStatus, 100, false)
				if bSnapshot.PID != snapshot.PID {
					t.Fatalf("second viewer PID = %d, want %d", bSnapshot.PID, snapshot.PID)
				}
			}
			assertSizeOwnerReply(t, snapshot, 100, true)
			assertSizeOwnerReply(t, status, 100, true)
			assertSizeOwnerPrompt(t, a, 100, 0)

			grid := 100
			for i, phase := range []struct{ owner, passive int }{{50, 60}, {100, 120}} {
				passiveResize := func() {
					t.Helper()
					sendSizeOwnerResize(t, b, phase.passive, 9, false)
					assertSizeOwnerReply(t, readSizeOwnerReply(t, b, "status"), grid, false)
				}

				if scenario == "B-first" {
					passiveResize()
					assertSizeOwnerPrompt(t, a, grid, i)
				}
				grid = phase.owner
				sendSizeOwnerResize(t, a, grid, 8, false)
				assertSizeOwnerReply(t, readSizeOwnerReply(t, a, "status"), grid, true)
				if b != nil {
					assertSizeOwnerReply(t, readSizeOwnerReply(t, b, "status"), grid, false)
				}
				a.output(t, fmt.Sprintf("R%02d-%03d\r", i+1, grid))
				if scenario == "A-first" {
					passiveResize()
				}
				assertSizeOwnerPrompt(t, a, grid, i+1)
				t.Logf("layout change %d: grid %dx8, %d cumulative redraws", i+1, grid, i+1)
			}
		})
	}
}

func TestSizeOwnerClaim(t *testing.T) {
	t.Parallel()
	a, _, _, attach := sizeOwnerFixture(t)
	b, _, _ := attach(100)
	// B's input must not take ownership. Even its pixel-only resize is ignored.
	assertSizeOwnerPrompt(t, b, 100, 0)
	sendSizeOwnerResize(t, b, 100, 9, false)
	assertSizeOwnerReply(t, readSizeOwnerReply(t, b, "status"), 100, false)
	assertSizeOwnerPrompt(t, b, 100, 0)

	sendSizeOwnerResize(t, b, 120, 8, true)
	assertSizeOwnerReply(t, readSizeOwnerReply(t, b, "status"), 120, true)
	assertSizeOwnerReply(t, readSizeOwnerReply(t, a, "status"), 120, false)
	a.output(t, "R01-120\r")
	sendSizeOwnerResize(t, a, 80, 8, false)
	assertSizeOwnerReply(t, readSizeOwnerReply(t, a, "status"), 120, false)
	assertSizeOwnerPrompt(t, b, 120, 1)

	sendSizeOwnerResize(t, a, 120, 8, true)
	assertSizeOwnerReply(t, readSizeOwnerReply(t, a, "status"), 120, true)
	assertSizeOwnerReply(t, readSizeOwnerReply(t, b, "status"), 120, false)
	assertSizeOwnerPrompt(t, b, 120, 1)
}

func TestSizeOwnerLeaves(t *testing.T) {
	t.Parallel()
	t.Run("disconnect promotes sole viewer", func(t *testing.T) {
		a, _, _, attach := sizeOwnerFixture(t)
		b, _, _ := attach(100)
		a.conn.Close()
		assertSizeOwnerReply(t, readSizeOwnerReply(t, b, "status"), 100, true)
		sendSizeOwnerResize(t, b, 120, 8, false)
		assertSizeOwnerReply(t, readSizeOwnerReply(t, b, "status"), 120, true)
		b.output(t, "R01-120\r")
		assertSizeOwnerPrompt(t, b, 120, 1)
	})

	t.Run("detach leaves multiple viewers ownerless", func(t *testing.T) {
		a, _, _, attach := sizeOwnerFixture(t)
		b, _, _ := attach(100)
		c, _, _ := attach(100)
		a.send(t, request{Op: "detach"})
		a.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
		for {
			var reply event
			err := a.decoder.Decode(&reply)
			if errors.Is(err, io.EOF) {
				break
			}
			if err != nil {
				t.Fatal(err)
			}
		}

		sendSizeOwnerResize(t, b, 120, 8, false)
		assertSizeOwnerReply(t, readSizeOwnerReply(t, b, "status"), 100, false)
		sendSizeOwnerResize(t, c, 80, 8, false)
		assertSizeOwnerReply(t, readSizeOwnerReply(t, c, "status"), 100, false)
		assertSizeOwnerPrompt(t, b, 100, 0)

		sendSizeOwnerResize(t, c, 80, 8, true)
		assertSizeOwnerReply(t, readSizeOwnerReply(t, c, "status"), 80, true)
		assertSizeOwnerReply(t, readSizeOwnerReply(t, b, "status"), 80, false)
		b.output(t, "R01-080\r")
		assertSizeOwnerPrompt(t, c, 80, 1)
	})

	t.Run("last viewer of an ownerless terminal is promoted", func(t *testing.T) {
		a, _, _, attach := sizeOwnerFixture(t)
		b, _, _ := attach(100)
		c, _, _ := attach(100)
		a.send(t, request{Op: "detach"})
		a.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
		for {
			var reply event
			if err := a.decoder.Decode(&reply); errors.Is(err, io.EOF) {
				break
			} else if err != nil {
				t.Fatal(err)
			}
		}
		c.conn.Close()
		assertSizeOwnerReply(t, readSizeOwnerReply(t, b, "status"), 100, true)
	})
}
