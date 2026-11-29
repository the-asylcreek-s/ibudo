package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"
)

// Set IBD215_OMP_CONFIG to the kali theme and optionally IBD215_ZSHRC to an
// existing .zshrc and IBD215_ZSHENV for its .zshenv. IBD215_WORKDIR
// preserves the run directories.
func TestIBD215OhMyPoshResize(t *testing.T) {
	config := os.Getenv("IBD215_OMP_CONFIG")
	if config == "" {
		t.Skip("set IBD215_OMP_CONFIG to kali.omp.json")
	}
	omp, err := exec.LookPath("oh-my-posh")
	if err != nil {
		t.Skip("oh-my-posh not installed")
	}
	config, err = filepath.Abs(config)
	if err != nil {
		t.Fatal(err)
	}
	theme, err := os.ReadFile(config)
	if err != nil {
		t.Fatal(err)
	}
	var document map[string]json.RawMessage
	var blocks []json.RawMessage
	if err := json.Unmarshal(theme, &document); err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(document["blocks"], &blocks); err != nil {
		t.Fatal(err)
	}
	var leftBlocks []json.RawMessage
	for _, raw := range blocks {
		var block struct {
			Alignment string
			Type      string
		}
		if err := json.Unmarshal(raw, &block); err != nil {
			t.Fatal(err)
		}
		if block.Alignment != "right" || block.Type != "prompt" {
			leftBlocks = append(leftBlocks, raw)
		}
	}
	if len(leftBlocks) == len(blocks) {
		t.Fatal("theme has no right-aligned prompt block")
	}
	document["blocks"], err = json.Marshal(leftBlocks)
	if err != nil {
		t.Fatal(err)
	}
	leftTheme, err := json.Marshal(document)
	if err != nil {
		t.Fatal(err)
	}

	fixture := func(t *testing.T) string {
		t.Helper()
		base := os.Getenv("IBD215_WORKDIR")
		if base == "" {
			return t.TempDir()
		}
		dir, err := os.MkdirTemp(base, "run-")
		if err != nil {
			t.Fatal(err)
		}
		dir, err = filepath.EvalSymlinks(dir)
		if err != nil {
			t.Fatal(err)
		}
		return dir
	}
	write := func(t *testing.T, path string, data []byte) {
		t.Helper()
		if err := os.WriteFile(path, data, 0600); err != nil {
			t.Fatal(err)
		}
	}
	leftConfig := filepath.Join(fixture(t), "kali-left.omp.json")
	write(t, leftConfig, leftTheme)
	resources, err := filepath.Abs("../Ibudo")
	if err != nil {
		t.Fatal(err)
	}
	for _, variant := range []struct {
		name, config, zshrc string
		markFirst           bool
	}{
		{name: "kali", config: config},
		{name: "left-only", config: leftConfig},
		{name: "kali-marked-first", config: config, markFirst: true},
		{name: "user-zshrc", zshrc: os.Getenv("IBD215_ZSHRC")},
	} {
		t.Run(variant.name, func(t *testing.T) {
			if variant.config == "" && variant.zshrc == "" {
				t.Skip("set IBD215_ZSHRC to exercise local startup")
			}
			dir := fixture(t)
			s := testServerInDir(t, dir)
			s.resourcesRoot = resources
			home := filepath.Join(dir, "shell-home")
			t.Setenv("HOME", home)
			t.Setenv("ZDOTDIR", home)
			t.Setenv("SHELL", "/bin/zsh")
			t.Setenv("PATH", filepath.Dir(omp)+string(os.PathListSeparator)+os.Getenv("PATH"))
			t.Setenv("XDG_CACHE_HOME", filepath.Join(home, ".cache"))
			t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, ".config"))
			t.Setenv("XDG_DATA_HOME", filepath.Join(home, ".local", "share"))
			t.Setenv("ZSH_CACHE_DIR", filepath.Join(home, ".cache", "oh-my-zsh"))
			t.Setenv("LC_ALL", "en_US.UTF-8")
			t.Setenv("IBD215_OMP_CONFIG", variant.config)
			t.Setenv("IBD215_ZSHRC", variant.zshrc)
			t.Setenv("IBD215_MARK_FIRST", fmt.Sprint(variant.markFirst))
			for _, key := range []string{"VIRTUAL_ENV", "CONDA_DEFAULT_ENV", "POSH_SESSION_ID", "POSH_NIX_CONTEXT"} {
				t.Setenv(key, "")
			}

			if variant.zshrc != "" && os.Getenv("IBD215_ZSHENV") != "" {
				write(t, filepath.Join(home, ".zshenv"), []byte(`_test_zsh_cache=$ZSH_CACHE_DIR
source "$IBD215_ZSHENV"
ZSH_CACHE_DIR=$_test_zsh_cache
unset _test_zsh_cache
`))
			}
			rc := `if [[ -n $IBD215_ZSHRC ]]; then
    zstyle ':omz:update' mode disabled
    source "$IBD215_ZSHRC"
else
    eval "$(oh-my-posh init zsh --config "$IBD215_OMP_CONFIG")"
fi
if [[ $IBD215_MARK_FIRST == true ]]; then
    precmd_functions=(${precmd_functions:#_ibudo_ghostty_deferred_init} _ibudo_ghostty_deferred_init)
fi
unset HISTFILE
SAVEHIST=0
# Wait for the wire viewer before emitting the first prompt.
read -r start
_omp_start_time=$(oh-my-posh get millis)
printf 'IBD215 hooks: %s\n' "${precmd_functions[*]}"
printf '\033[3J\033[2J\033[Hhistory\n'
`
			write(t, filepath.Join(home, ".zshrc"), []byte(rc))
			for _, scenario := range []struct {
				label string
				cols  int
			}{
				{"single-19", 19},
				{"single-18", 18},
				{"single-20", 20},
				{"single-14", 14},
				{"burst", 19},
				{"after-command-19", 19},
			} {
				label := scenario.label
				if label == "after-command-19" && (variant.markFirst || variant.name == "left-only") {
					continue
				}
				t.Run(label, func(t *testing.T) {
					client := connectTest(t, s)
					client.send(t, request{
						Op: "attach", TerminalID: label, Backend: "ghostty",
						Cols: 32, Rows: 12, HostDefaults: true,
					})
					client.kind(t, "snapshot")
					client.kind(t, "status")
					s.mu.Lock()
					term := s.terminals[label]
					s.mu.Unlock()
					client.send(t, request{Op: "input", Data: []byte("start\n")})
					events := make(chan event, 64)
					readErr := make(chan error, 1)
					stop := make(chan struct{})
					t.Cleanup(func() { close(stop) })
					client.conn.SetReadDeadline(time.Time{})
					go func() {
						for {
							var e event
							if err := client.decoder.Decode(&e); err != nil {
								readErr <- err
								return
							}
							select {
							case events <- e:
							case <-stop:
								return
							}
						}
					}()
					resize := func(width int) {
						client.send(t, request{Op: "resize", Cols: width, Rows: 12})
					}
					wantHeaders := 1
					capture := func(width int) {
						t.Helper()
						var raw []byte
						var applied []int
						timer := time.NewTimer(5 * time.Second)
						defer timer.Stop()
					drain:
						for {
							select {
							case err := <-readErr:
								t.Fatal(err)
							case <-timer.C:
								if !bytes.Contains(raw, []byte("└─")) {
									t.Fatalf("waiting for %d-column prompt, raw=%q", width, raw)
								}
								break drain
							case e := <-events:
								switch e.Type {
								case "output":
									raw = append(raw, e.Data...)
								case "status":
									applied = append(applied, e.Cols)
								case "error":
									t.Fatal(e.Message)
								}
								if bytes.Contains(raw, []byte("└─")) {
									// Include late ZLE and async prompt writes.
									timer.Reset(200 * time.Millisecond)
								}
							}
						}
						term.mu.Lock()
						all, err := term.emu.activeText()
						term.mu.Unlock()
						if err != nil {
							t.Fatal(err)
						}
						headers := bytes.Count(all, []byte("┌──"))
						t.Logf("cols=%d applied=%v headers=%d raw=%q history+visible=%q", width, applied, headers, raw, all)
						if width != 32 && (len(applied) != 1 || applied[0] != width) {
							t.Errorf("applied widths = %v, want [%d]", applied, width)
						}
						if headers != wantHeaders || bytes.Count(all, []byte("history")) != 1 {
							t.Errorf("%d columns: expected %d headers and preserved preceding output", width, wantHeaders)
						}
					}
					capture(32)
					if label == "after-command-19" {
						// Exercise the later precmd after the first ZLE line-init ran.
						client.send(t, request{Op: "input", Data: []byte(":\r")})
						wantHeaders = 2 // The prior command line remains in history.
						capture(32)
					}
					if label == "burst" {
						for width := 31; width > 14; width-- {
							resize(width)
							time.Sleep(25 * time.Millisecond)
						}
						for width := 14; width < scenario.cols; width++ {
							resize(width)
							time.Sleep(25 * time.Millisecond)
						}
					}
					resize(scenario.cols)
					capture(scenario.cols)
					resize(52)
					capture(52)
				})
			}
		})
	}
}
