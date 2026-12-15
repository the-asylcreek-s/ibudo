package toolpath

import (
	"context"
	"slices"
	"testing"
)

func TestTmuxCommandNeverStartsServer(t *testing.T) {
	t.Parallel()
	cmd := TmuxCommand(context.Background(), "/bin/tmux", "-S", "/s", "list-clients")
	want := []string{"/bin/tmux", "-u", "-N", "-S", "/s", "list-clients"}
	if !slices.Equal(cmd.Args, want) {
		t.Fatalf("argv = %q, want %q", cmd.Args, want)
	}
}

func TestTmuxEnvironmentKeepsOnlyAllowlist(t *testing.T) {
	t.Parallel()
	got := tmuxEnvironment([]string{
		"PATH=/bin", "HOME=/h", "USER=u", "LOGNAME=u", "LANG=C", "LC_ALL=C", "LC_CTYPE=C",
		"TMUX_TMPDIR=/t", "TERM=xterm",
		"TMUX=/s,1,0", "TMUX_PANE=%1", "SSH_AUTH_SOCK=/a", "GH_TOKEN=x", "LCX=1", "NO_EQUALS",
	})
	want := []string{
		"PATH=/bin", "HOME=/h", "USER=u", "LOGNAME=u", "LANG=C", "LC_ALL=C", "LC_CTYPE=C",
		"TMUX_TMPDIR=/t", "TERM=xterm",
	}
	if !slices.Equal(got, want) {
		t.Fatalf("env = %q, want %q", got, want)
	}
}
