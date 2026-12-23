package server

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"ibudo-remote/fishshell"

	"ibudo-terminal-server/internal/vt"
)

func TestFishPromptSurvivesResize(t *testing.T) {
	t.Parallel()
	fish, err := exec.LookPath("fish")
	if err != nil {
		t.Skip(err)
	}
	const rows = 20
	home := t.TempDir()
	config := filepath.Join(home, ".config", "fish")
	if err := os.MkdirAll(config, 0700); err != nil {
		t.Fatal(err)
	}
	const repaint = "\x18"
	const settings = "set -g fish_greeting HISTORY\nfunction fish_prompt; echo -n 'PROMPT> '; end\n" +
		"bind \\cx 'commandline -f repaint'\n"
	if err := os.WriteFile(filepath.Join(config, "config.fish"), []byte(settings), 0600); err != nil {
		t.Fatal(err)
	}

	s := testServer(t)
	client := connectTest(t, s)
	client.send(t, request{
		Op: "attach", TerminalID: "fish", Backend: "ghostty", Cols: 80, Rows: rows,
		// Start fish after attach so its initial output goes through the stream.
		Command: &launchCommand{Kind: "direct", Arguments: []string{
			"/bin/sh", "-c", `read -r start; exec "$0" "$@"`, fish, "-l", "-C", fishshell.Init,
		}},
		Environment: map[string]string{
			"HOME": home, "PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "LC_ALL": "en_US.UTF-8",
			// Otherwise a first run builds completions in the background, still writing at cleanup.
			"FISH_UNIT_TESTS_RUNNING": "1",
		},
	})
	client.kind(t, "snapshot")
	client.kind(t, "status")
	s.mu.Lock()
	term := s.terminals["fish"]
	s.mu.Unlock()

	// After a full reset Ghostty expects shells to redraw a marked prompt, as the app's terminal does.
	newApp := func(replay []byte) *vt.Emulator {
		t.Helper()
		emu, err := vt.New(80, rows, -1)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(emu.Close)
		emu.Write(replay)
		return emu
	}
	app := newApp([]byte("\x1bc"))
	screens := map[string]*vt.Emulator{"app": app}
	text := func(emu *vt.Emulator) string {
		t.Helper()
		all, err := emu.ActiveText()
		if err != nil {
			t.Fatal(err)
		}
		return string(bytes.Join(bytes.Fields(all), nil))
	}
	drain := func(done func(event) bool) (wrote bool) {
		t.Helper()
		client.until(t, func(e event) bool {
			if e.Type == "output" {
				for _, screen := range screens {
					screen.Write(e.Data)
				}
				wrote = true
			}
			return done(e)
		})
		return wrote
	}
	// fish repaints while it highlights, and output that crosses a resize legitimately differs
	// between the screens, so wait until it has been quiet for about 100 ms.
	settle := func() {
		t.Helper()
		for quiet := 0; quiet < 20; quiet++ {
			time.Sleep(5 * time.Millisecond)
			client.send(t, request{Op: "status"})
			if drain(func(e event) bool { return e.Type == "status" }) {
				quiet = 0
			}
		}
	}
	waitFor := func(want string) {
		t.Helper()
		drain(func(event) bool { return strings.Contains(text(app), want) })
		settle()
	}

	resize := func(cols int) {
		t.Helper()
		for _, screen := range screens {
			screen.Resize(cols, rows, 0, 0)
		}
		client.send(t, request{Op: "resize", Cols: cols, Rows: rows})
		drain(func(e event) bool { return e.Type == "status" && e.Cols == cols })
		settle()
	}
	check := func(cols int, wants ...string) {
		t.Helper()
		term.mu.Lock()
		got := map[string]string{"server": text(term.emu)}
		term.mu.Unlock()
		for name, screen := range screens {
			got[name] = text(screen)
		}
		for name, shown := range got {
			for _, want := range wants {
				if strings.Count(shown, want) != 1 {
					t.Errorf("%d columns: %s shows %q, want one %q", cols, name, shown, want)
				}
			}
		}
	}

	client.send(t, request{Op: "input", Data: []byte("start\n")})
	waitFor("PROMPT>")
	// fish prints this above a prompt it draws again, without a new prompt event.
	client.send(t, request{Op: "input", Data: []byte("echo )\r")})
	waitFor("Unexpected")
	for _, cols := range []int{50, 80} {
		resize(cols)
		check(cols, "HISTORY", "Unexpected")
	}
	// Only a fish that marks each prompt it draws keeps a wrapped line intact on resize.
	marksPrompts := exec.Command(fish, "--no-config", "-c", "string match -qr '^[4-9]' -- $version")
	marksPrompts.Env = []string{"HOME=" + home}
	const clearLine = "\x15"
	typed := "echo" + strings.Repeat("abcdefghi", 12) + "END"
	if marksPrompts.Run() != nil {
		// A shell started from fish still redraws its own marked prompt.
		client.send(t, request{Op: "input", Data: []byte(clearLine + `env PS1="%{"\e"]133;A"\a"%}INNER> " /bin/zsh -f` + "\r")})
		waitFor("-fINNER>")
		client.send(t, request{Op: "input", Data: []byte("echo KEPT\r")})
		waitFor("KEPTINNER>")
		client.send(t, request{Op: "input", Data: []byte(typed)})
		waitFor(typed)
		for _, cols := range []int{50, 30, 80} {
			resize(cols)
			check(cols, "echoKEPTKEPTINNER>"+typed)
		}
		return
	}

	client.send(t, request{Op: "input", Data: []byte(clearLine + typed)})
	waitFor(typed)

	// An app that attaches now gets the prompt without its mark, until fish draws it again.
	term.mu.Lock()
	replay, err := term.emu.Snapshot()
	term.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	screens["reattached app"] = newApp(replay)
	client.send(t, request{Op: "input", Data: []byte(repaint)})
	settle()

	for _, cols := range []int{50, 30, 80} {
		resize(cols)
		// Typing shows whether fish and the terminal still agree on where the prompt is.
		typed += "x"
		client.send(t, request{Op: "input", Data: []byte("x")})
		settle()
		// The error ends right above the prompt, where a wrong erase or a leftover prompt shows.
		check(cols, "HISTORY", "parenthesisecho)^PROMPT>"+typed)
	}
}
