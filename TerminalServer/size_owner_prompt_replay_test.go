package main

import (
	"bytes"
	"fmt"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// The SIGWINCH redraw follows the sequence captured from /bin/zsh -dfi
// with a two-line prompt and RPROMPT=RIGHT in xterm-256color.
const multilineSizeOwnerPrompt = `
import os, signal, tty

tty.setraw(0)
prompt = "┌──(asyl㉿asyl-book)-[~]\r\n└─$ \033[K"
def show():
    cols = os.get_terminal_size(0).columns
    os.write(1, (prompt + f"\033[{cols-10}CRIGHT\033[{cols-5}D").encode())
def redraw(*_):
    os.write(1, b"\r\r\033[A\033[0m\033[27m\033[24m\033[J")
    show()

signal.signal(signal.SIGWINCH, redraw)
os.write(1, b"READY")
while command := os.read(0, 1):
    if command == b"I":
        os.write(1, b"\033[2J\033[3J\033[H" + b"history\r\n" * 10)
        show()
    elif command == b"D":
        redraw()
    elif command == b"N":
        os.write(1, b"\r\n" + b"output\r\n" * 10)
        show()
`

func TestSizeOwnerMultilinePromptReplay(t *testing.T) {
	for _, scenario := range []struct {
		name          string
		applyEarly    bool
		redrawAtSplit bool
	}{
		{"idle", true, false},
		{"pending-wide-redraw/early", true, true},
		{"pending-wide-redraw/ordered", false, true},
	} {
		t.Run(scenario.name, func(t *testing.T) {
			s := testServer(t)
			python, err := exec.LookPath("python3")
			if err != nil {
				t.Fatal(err)
			}
			launch := request{
				Op: "attach", Backend: "ghostty", TerminalID: "prompt",
				Cols: 100, Rows: 8, CellWidth: 8, CellHeight: 16,
				Command:     &launchCommand{Kind: "direct", Arguments: []string{python, "-I", "-S", "-c", multilineSizeOwnerPrompt}},
				Environment: map[string]string{"HOME": filepath.Join(s.dir, "shell-home"), "PATH": "/usr/bin:/bin"},
			}
			type viewer struct {
				wire *wireClient
				emu  *emulator
				grid int
			}
			attach := func() *viewer {
				wire := connectTest(t, s)
				wire.send(t, launch)
				snapshot := readSizeOwnerReply(t, wire, "snapshot")
				emu, err := newEmulator(snapshot.Cols, snapshot.Rows, -1)
				if err != nil {
					t.Fatal(err)
				}
				t.Cleanup(emu.close)
				emu.write(snapshot.Data)
				readSizeOwnerReply(t, wire, "status")
				return &viewer{wire, emu, snapshot.Cols}
			}
			owner := attach()
			// READY can be in the initial snapshot or arrive as live output.
			initial, err := owner.emu.visibleText()
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Contains(initial, []byte("READY")) {
				owner.wire.output(t, "READY")
			}
			follower := attach()
			readRedraw := func(v *viewer, cols int) {
				t.Helper()
				var bytesSeen []byte
				v.wire.until(t, func(e event) bool {
					switch e.Type {
					case "status":
						if v.grid != e.Cols {
							v.emu.resize(e.Cols, e.Rows, 8, 16)
							v.grid = e.Cols
						}
					case "output":
						v.emu.write(e.Data)
						bytesSeen = append(bytesSeen, e.Data...)
					}
					return bytes.Contains(bytesSeen, []byte(fmt.Sprintf("RIGHT\x1b[%dD", cols-5)))
				})
			}
			text := func(v *viewer, visibleOnly bool) string {
				t.Helper()
				read := v.emu.activeText
				if visibleOnly {
					read = v.emu.visibleText
				}
				value, err := read()
				if err != nil {
					t.Fatal(err)
				}
				return string(value)
			}
			compare := func(phase string, sameViewport bool, extra int) {
				t.Helper()
				ownerVisible, followerVisible := text(owner, true), text(follower, true)
				ownerAll, followerAll := text(owner, false), text(follower, false)
				prompt := "┌──(asyl㉿asyl-book)-[~]"
				t.Logf("%s: viewportEqual=%t historyAndViewportEqual=%t prompt counts=%d/%d", phase, ownerVisible == followerVisible, ownerAll == followerAll, strings.Count(ownerAll, prompt), strings.Count(followerAll, prompt))
				if (ownerVisible == followerVisible) != sameViewport {
					t.Errorf("unexpected viewport comparison\nowner: %q\nfollower: %q", ownerVisible, followerVisible)
				}
				expected := followerAll
				if extra > 0 {
					expected = strings.Replace(expected, prompt, prompt+"\n"+prompt, 1)
				}
				if ownerAll != expected {
					t.Errorf("unexpected history or viewport rows\nowner: %q\nexpected: %q", ownerAll, expected)
				}
			}
			input := func(value string) { owner.wire.send(t, request{Op: "input", Data: []byte(value)}) }
			input("I")
			readRedraw(owner, 100)
			readRedraw(follower, 100)
			compare("initial", true, 0)

			extra := 0
			if scenario.applyEarly && scenario.redrawAtSplit {
				extra = 1
			}
			for _, next := range []int{50, 100} {
				prev := owner.grid
				pending := next == 50 && scenario.redrawAtSplit
				if pending {
					input("D")
					// The follower observing the redraw proves the old-grid
					// bytes are already queued for the owner.
					readRedraw(follower, prev)
				}
				if scenario.applyEarly {
					owner.emu.resize(next, 8, 8, 16)
					owner.grid = next
				}
				sendSizeOwnerResize(t, owner.wire, next, 8, false)
				if pending {
					readRedraw(owner, prev)
				}
				readRedraw(owner, next)
				readRedraw(follower, next)
				compare(fmt.Sprintf("grid %d", next), extra == 0, extra)
			}
			input("N")
			readRedraw(owner, 100)
			readRedraw(follower, 100)
			sendSizeOwnerResize(t, follower.wire, 100, 8, true)
			assertSizeOwnerReply(t, readSizeOwnerReply(t, owner.wire, "status"), 100, false)
			assertSizeOwnerReply(t, readSizeOwnerReply(t, follower.wire, "status"), 100, true)
			compare("after scrolling and handing off ownership", true, extra)
		})
	}
}
