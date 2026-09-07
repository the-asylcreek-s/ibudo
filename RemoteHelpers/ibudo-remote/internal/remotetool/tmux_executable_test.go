package remotetool

import (
	"errors"
	"reflect"
	"testing"
)

func TestTmuxExecutableSupportsHomebrewOutsideSSHPath(t *testing.T) {
	var attempted []string
	executable, err := tmuxExecutable(func(candidate string) (string, error) {
		attempted = append(attempted, candidate)
		if candidate == "/opt/homebrew/bin/tmux" {
			return candidate, nil
		}
		return "", errors.New("not in SSH PATH")
	})
	if err != nil || executable != "/opt/homebrew/bin/tmux" {
		t.Fatalf("Homebrew executable unavailable: %q %v", executable, err)
	}
	if !reflect.DeepEqual(attempted, []string{"tmux", "/opt/homebrew/bin/tmux"}) {
		t.Fatalf("unexpected candidates: %v", attempted)
	}
}

func TestTmuxExecutablePreservesPathAndFailsClosed(t *testing.T) {
	executable, err := tmuxExecutable(func(candidate string) (string, error) {
		if candidate != "tmux" {
			t.Fatalf("ignored working PATH: %s", candidate)
		}
		return "/custom/bin/tmux", nil
	})
	if err != nil || executable != "/custom/bin/tmux" {
		t.Fatal("PATH executable changed")
	}
	var attempted []string
	_, err = tmuxExecutable(func(candidate string) (string, error) {
		attempted = append(attempted, candidate)
		return "", errors.New("unavailable")
	})
	if err == nil || !reflect.DeepEqual(attempted, []string{"tmux", "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"}) {
		t.Fatalf("lookup did not fail within fixed candidates: %v %v", attempted, err)
	}
}
