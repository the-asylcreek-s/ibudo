package server

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/creack/pty"

	"ibudo-terminal-server/internal/vt"
)

func TestIBD215WrappedZshPromptResize(t *testing.T) {
	t.Parallel()
	const rows = 12
	const initialCols = 52
	const queuedCols = 80
	const header = "┌──(user㉿host)-[~]"
	const right = "0ms ✓"

	dir := os.Getenv("IBD215_TMPDIR")
	if dir == "" {
		dir = t.TempDir()
	}

	integration, err := filepath.Abs("../../../Ibudo/shell-integration/zsh/ghostty-integration")
	if err != nil {
		t.Fatal(err)
	}

	for _, variant := range []string{"unmarked", "ibudo", "ghostty-marks", "ibudo-queued", "ibudo-late-prompt"} {
		t.Run(variant, func(t *testing.T) {
			s := testServer(t)
			client := connectTest(t, s)
			client.send(t, request{
				Op: "attach", TerminalID: "wrapped-zsh", Backend: "ghostty",
				Cols: initialCols, Rows: rows,
				// Start zsh after attach so its initial output goes through the stream.
				Command: &launchCommand{Kind: "direct", Arguments: []string{
					"/bin/sh", "-c", "read -r start; exec /bin/zsh -fi",
				}},
				Environment: map[string]string{
					"HOME": dir, "ZDOTDIR": dir, "PATH": "/usr/bin:/bin",
					"TERM": "xterm-256color", "LC_ALL": "en_US.UTF-8", "IBD215_INTEGRATION": integration,
				},
			})
			client.kind(t, "snapshot")
			client.kind(t, "status")
			client.send(t, request{Op: "input", Data: []byte("start\n")})
			client.output(t, "\x1b[?2004h")
			s.mu.Lock()
			term := s.terminals["wrapped-zsh"]
			s.mu.Unlock()

			setup := "unsetopt PROMPT_SP; PS1=$'" + header + "\\n└─$ '; RPROMPT='" + right + "'; "
			switch variant {
			case "ibudo", "ibudo-queued":
				setup += `source "$IBD215_INTEGRATION"; `
			case "ibudo-late-prompt":
				setup += `source "$IBD215_INTEGRATION"; ` +
					`late_prompt_value=$PS1; late_prompt() { PS1=$late_prompt_value; }; precmd_functions+=(late_prompt); `
			case "ghostty-marks":
				// Match stock Ghostty zsh's stable PS1 markers, including its
				// prompt start without Ibudo's explicit redraw=1 argument.
				setup += "PS1=$'%{\\e]133;A;cl=line\\a%}" + header +
					"\\n%{\\e]133;P;k=s\\a%}└─$ %{\\e]133;B\\a%}'; "
			}
			// Clear startup and bootstrap echoes. Keep one line of preceding
			// output to catch a redraw that erases too far up.
			setup += "printf '\\033[3J\\033[2J\\033[Hhistory\\n'\r"
			client.send(t, request{Op: "input", Data: []byte(setup)})
			if variant == "ibudo-late-prompt" {
				var firstPrompt []byte
				client.until(t, func(e event) bool {
					firstPrompt = append(firstPrompt, e.Data...)
					return bytes.Contains(firstPrompt, []byte("\x1b[?2004h"))
				})
				const start = "\x1b]133;A;cl=line;redraw=1\a"
				markedPrompt := start + header + "\r\n\x1b]133;P;k=s\a└─$ \x1b]133;B\a"
				if !bytes.Contains(firstPrompt, []byte(markedPrompt)) || bytes.Count(firstPrompt, []byte(start)) != 1 {
					t.Errorf("first prompt should carry one set of OSC 133 markers: %q", firstPrompt)
				}
			} else {
				client.output(t, "\x1b[?2004h")
			}

			dump := func(label string, emu *vt.Emulator) []byte {
				t.Helper()
				visible, err := emu.VisibleText()
				if err != nil {
					t.Fatal(err)
				}
				all, err := emu.ActiveText()
				if err != nil {
					t.Fatal(err)
				}
				x, y := emu.CursorPosition()
				t.Logf("%s cursor=(%d,%d) visible=%q history+visible=%q", label, x, y, visible, all)
				return all
			}
			rightPromptEnd := func(cols int) string {
				return fmt.Sprintf("%s\x1b[%dD", right, cols-5)
			}
			assertPrompt := func(cols, headers, historyLines int, all []byte) {
				t.Helper()
				for _, marker := range []string{"┌──", "└─$", right, "history"} {
					want := 1
					if marker == "┌──" {
						want = headers
					} else if marker == "history" {
						want = historyLines
					}
					if count := bytes.Count(all, []byte(marker)); count != want {
						t.Errorf("%d columns: found %d copies of %q, want %d", cols, count, marker, want)
					}
				}
			}
			dumpTerminal := func(label string) []byte {
				term.mu.Lock()
				defer term.mu.Unlock()
				return dump(label, term.emu)
			}
			assertPrompt(initialCols, 1, 1, dumpTerminal("52 columns initial"))
			for i, cols := range []int{14, 52, 15, 20, 17, 52} {
				var viewer *vt.Emulator
				if variant == "ibudo" && cols == 14 {
					term.mu.Lock()
					snapshot, err := term.emu.Snapshot()
					term.mu.Unlock()
					if err != nil {
						t.Fatal(err)
					}
					t.Logf("repair snapshot contains OSC 133=%t", bytes.Contains(snapshot, []byte("\x1b]133;")))
					viewer, err = vt.New(initialCols, rows, -1)
					if err != nil {
						t.Fatal(err)
					}
					defer viewer.Close()
					viewer.Write(snapshot)
					viewer.Resize(cols, rows, 0, 0)
				}
				if variant == "ibudo-queued" {
					client.send(t, request{Op: "resize", Cols: queuedCols, Rows: rows})
				}
				client.send(t, request{Op: "resize", Cols: cols, Rows: rows})
				var redraw []byte
				client.until(t, func(e event) bool {
					if e.Type == "status" && e.Cols != cols {
						t.Errorf("intermediate grid %dx%d applied before %dx%d", e.Cols, e.Rows, cols, rows)
					}
					if e.Type == "output" {
						redraw = append(redraw, e.Data...)
					}
					return bytes.HasSuffix(redraw, []byte(rightPromptEnd(cols)))
				})
				t.Logf("%d columns zsh redraw=%q", cols, redraw)
				if viewer != nil {
					viewer.Write(redraw)
					dump("14 columns snapshot viewer after zsh redraw", viewer)
				}
				headers, historyLines := 1, 1
				if variant == "unmarked" || variant == "ghostty-marks" {
					// These controls already duplicate on wrapping shrinks and
					// erase the preceding line when widening again.
					if cols < 19 {
						headers = 2
					}
					if i > 0 {
						historyLines = 0
					}
				}
				assertPrompt(cols, headers, historyLines, dumpTerminal(fmt.Sprintf("%d columns after zsh redraw", cols)))
			}
		})
	}
}

func TestIBD215ResizeBurstAppliesLastSize(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	client := connectTest(t, s)
	client.send(t, request{
		Op: "attach", TerminalID: "resize-burst", Backend: "ghostty", Cols: 52, Rows: 12,
		Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/sleep", "60"}},
	})
	client.kind(t, "snapshot")
	client.kind(t, "status")

	client.send(t, request{Op: "resize", Cols: 80, Rows: 30})
	client.send(t, request{Op: "resize", Cols: 28, Rows: 10})
	last := request{Op: "resize", Cols: 73, Rows: 19, CellWidth: 9, CellHeight: 17}
	client.send(t, last)
	if status := client.kind(t, "status"); status.Cols != last.Cols || status.Rows != last.Rows {
		t.Fatalf("resize status = %dx%d, want %dx%d", status.Cols, status.Rows, last.Cols, last.Rows)
	}

	assertIBD215ResizeGrid(t, s, "resize-burst", last)
}

func TestIBD215PendingClaimDisconnectRestoresOwnerResize(t *testing.T) {
	quietPeriod := resizeQuietPeriod
	resizeQuietPeriod = time.Second
	t.Cleanup(func() { resizeQuietPeriod = quietPeriod })
	s := testServer(t)
	owner, claimer := connectTest(t, s), connectTest(t, s)
	attach := request{
		Op: "attach", TerminalID: "resize-claim", Backend: "ghostty", Cols: 52, Rows: 12,
		Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/sleep", "60"}},
	}
	for _, client := range []*wireClient{owner, claimer} {
		client.send(t, attach)
		client.kind(t, "snapshot")
		client.kind(t, "status")
	}

	last := request{Op: "resize", Cols: 73, Rows: 19, CellWidth: 9, CellHeight: 17}
	owner.send(t, last)
	// The status reply confirms A's request was processed before B's claim.
	owner.send(t, request{Op: "status"})
	if status := owner.kind(t, "status"); status.Cols != attach.Cols || status.Rows != attach.Rows {
		t.Fatalf("owner resize committed before claim: %dx%d", status.Cols, status.Rows)
	}
	claimer.send(t, request{Op: "resize", Claim: true, Cols: 80, Rows: 30})
	claimer.send(t, request{Op: "status"})
	if status := claimer.kind(t, "status"); status.Cols != attach.Cols || status.Rows != attach.Rows {
		t.Fatalf("a resize committed before disconnect: %dx%d", status.Cols, status.Rows)
	}
	claimer.conn.Close()

	owner.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	for {
		var status event
		if err := owner.decoder.Decode(&status); err != nil {
			t.Errorf("owner did not receive a resize status: %v", err)
			break
		}
		if status.Type == "status" {
			if status.Cols != last.Cols || status.Rows != last.Rows || status.SizeOwner == nil || !*status.SizeOwner {
				t.Errorf("resize status = %dx%d, owner = %t, want %dx%d with A as owner", status.Cols, status.Rows, status.SizeOwner != nil && *status.SizeOwner, last.Cols, last.Rows)
			}
			break
		}
	}
	assertIBD215ResizeGrid(t, s, attach.TerminalID, last)
}

func assertIBD215ResizeGrid(t *testing.T, s *server, id string, last request) {
	t.Helper()
	s.mu.Lock()
	term := s.terminals[id]
	s.mu.Unlock()
	term.mu.Lock()
	defer term.mu.Unlock()
	size, err := pty.GetsizeFull(term.master)
	if err != nil {
		t.Fatal(err)
	}
	want := pty.Winsize{
		Cols: uint16(last.Cols), Rows: uint16(last.Rows),
		X: uint16(last.Cols * last.CellWidth), Y: uint16(last.Rows * last.CellHeight),
	}
	if *size != want {
		t.Errorf("PTY winsize = %+v, want %+v", size, want)
	}
	// Ghostty clamps cursor addressing to the size of its active grid.
	term.emu.Write([]byte("\x1b[9999;9999H"))
	if x, y := term.emu.CursorPosition(); int(x)+1 != last.Cols || int(y)+1 != last.Rows {
		t.Errorf("emulator grid = %dx%d, want %dx%d", x+1, y+1, last.Cols, last.Rows)
	}
}
