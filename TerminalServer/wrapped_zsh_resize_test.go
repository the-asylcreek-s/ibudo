package main

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"

	"github.com/creack/pty"
)

func TestIBD215WrappedZshPromptResize(t *testing.T) {
	const rows = 12
	const initialCols = 52
	const queuedCols = 80
	const header = "┌──(user㉿host)-[~]"
	const right = "0ms ✓"

	dir := os.Getenv("IBD215_TMPDIR")
	if dir == "" {
		dir = t.TempDir()
	}

	integration, err := filepath.Abs("../Ibudo/shell-integration/zsh/ghostty-integration")
	if err != nil {
		t.Fatal(err)
	}

	for _, variant := range []string{"unmarked", "ibudo", "ghostty-marks", "ibudo-queued"} {
		t.Run(variant, func(t *testing.T) {
			cmd := exec.Command("/bin/zsh", "-fi")
			cmd.Dir = dir
			cmd.Env = []string{
				"HOME=" + dir, "ZDOTDIR=" + dir, "PATH=/usr/bin:/bin",
				"TERM=xterm-256color", "LC_ALL=en_US.UTF-8", "IBD215_INTEGRATION=" + integration,
			}
			master, err := pty.StartWithSize(cmd, &pty.Winsize{Cols: initialCols, Rows: rows})
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() {
				_ = cmd.Process.Kill()
				_ = cmd.Wait()
				_ = master.Close()
			})
			e, err := newEmulator(initialCols, rows, int(master.Fd()))
			if err != nil {
				t.Fatal(err)
			}
			defer e.close()
			term := terminal{cols: initialCols, rows: rows, master: master, emu: e}

			chunks := make(chan []byte)
			stop := make(chan struct{})
			defer close(stop)
			go func() {
				defer close(chunks)
				for {
					var buf [4096]byte
					n, err := master.Read(buf[:])
					if n > 0 {
						select {
						case chunks <- buf[:n]:
						case <-stop:
							return
						}
					}
					if err != nil {
						return
					}
				}
			}()

			readThrough := func(suffix string) []byte {
				t.Helper()
				timer := time.NewTimer(3 * time.Second)
				defer timer.Stop()
				var output []byte
				for {
					select {
					case data, ok := <-chunks:
						if !ok {
							t.Fatalf("zsh PTY closed after %q, waiting for %q", output, suffix)
						}
						output = append(output, data...)
						if bytes.HasSuffix(output, []byte(suffix)) {
							return output
						}
					case <-timer.C:
						t.Fatalf("zsh redraw timed out after %q, waiting for %q", output, suffix)
					}
				}
			}
			e.write(readThrough("\x1b[?2004h"))

			setup := "unsetopt PROMPT_SP; PS1=$'" + header + "\\n└─$ '; RPROMPT='" + right + "'; "
			switch variant {
			case "ibudo", "ibudo-queued":
				setup += `source "$IBD215_INTEGRATION"; `
			case "ghostty-marks":
				// Match stock Ghostty zsh's stable PS1 markers, including its
				// prompt start without Ibudo's explicit redraw=1 argument.
				setup += "PS1=$'%{\\e]133;A;cl=line\\a%}" + header +
					"\\n%{\\e]133;P;k=s\\a%}└─$ %{\\e]133;B\\a%}'; "
			}
			// Clear startup and bootstrap echoes. Keep one line of preceding
			// output to catch a redraw that erases too far up.
			setup += "printf '\\033[3J\\033[2J\\033[Hhistory\\n'\r"
			if _, err := master.WriteString(setup); err != nil {
				t.Fatal(err)
			}
			e.write(readThrough("\x1b[?2004h"))

			dump := func(label string, emu *emulator) []byte {
				t.Helper()
				visible, err := emu.visibleText()
				if err != nil {
					t.Fatal(err)
				}
				all, err := emu.activeText()
				if err != nil {
					t.Fatal(err)
				}
				x, y := emu.cursorPosition()
				t.Logf("%s cursor=(%d,%d) visible=%q history+visible=%q", label, x, y, visible, all)
				return all
			}
			rightPromptEnd := func(cols int) string {
				return fmt.Sprintf("%s\x1b[%dD", right, cols-5)
			}
			assertSinglePrompt := func(cols int, all []byte) {
				t.Helper()
				for _, marker := range []string{"┌──", "└─$", right, "history"} {
					if count := bytes.Count(all, []byte(marker)); count != 1 {
						t.Errorf("%d columns: found %d copies of %q, want 1", cols, count, marker)
					}
				}
			}
			assertSinglePrompt(initialCols, dump("52 columns initial", e))
			for _, cols := range []int{14, 52, 15, 20, 17, 52} {
				var queued []byte
				if variant == "ibudo-queued" {
					// Let zsh finish the intermediate redraw while its output is
					// still pending at the parser. Apply it after the next resize.
					term.resize(request{}, queuedCols, rows)
					queued = readThrough(rightPromptEnd(queuedCols))
					t.Logf("%d columns queued zsh redraw=%q", queuedCols, queued)
				}
				var viewer *emulator
				if variant == "ibudo" && cols == 14 {
					snapshot, err := e.snapshot()
					if err != nil {
						t.Fatal(err)
					}
					t.Logf("repair snapshot contains OSC 133=%t", bytes.Contains(snapshot, []byte("\x1b]133;")))
					viewer, err = newEmulator(initialCols, rows, -1)
					if err != nil {
						t.Fatal(err)
					}
					defer viewer.close()
					viewer.write(snapshot)
					viewer.resize(cols, rows, 0, 0)
				}
				term.resize(request{}, cols, rows)
				dump(fmt.Sprintf("%d columns before zsh redraw", cols), e)
				redraw := readThrough(rightPromptEnd(cols))
				if len(queued) > 0 {
					e.write(queued)
					dump(fmt.Sprintf("%d columns after delayed %d-column redraw", cols, queuedCols), e)
				}
				e.write(redraw)
				t.Logf("%d columns zsh redraw=%q", cols, redraw)
				if viewer != nil {
					viewer.write(redraw)
					dump("14 columns snapshot viewer after zsh redraw", viewer)
				}
				assertSinglePrompt(cols, dump(fmt.Sprintf("%d columns after zsh redraw", cols), e))
			}
		})
	}
}
