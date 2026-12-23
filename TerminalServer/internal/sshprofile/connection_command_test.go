package sshprofile

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestSSHSlaveAndOwnerEnvironmentCannotUseViewerLaunchSettings(t *testing.T) {
	t.Setenv("IBUDO_REMOTE_CWD_CHANNEL", "private")
	t.Setenv("SSH_ASKPASS", "/evil")
	t.Setenv("SSH_AUTH_SOCK", "/owner/agent")
	env, home, err := OwnerEnvironment()
	if err != nil || home == "" {
		t.Fatal(err)
	}
	joined := strings.Join(env, "\n")
	if strings.Contains(joined, "IBUDO_REMOTE_CWD_CHANNEL") || strings.Contains(joined, "/evil") || !strings.Contains(joined, "SSH_AUTH_SOCK=/owner/agent") {
		t.Fatal(joined)
	}
	args := SlaveArguments([]string{"-i", "/key", "-F", "/config", "-o", "ProxyCommand=unexpected", "host"}, "/private/s", true)
	joined = strings.Join(args, " ")
	if strings.Contains(joined, "/key") || strings.Contains(joined, "/config") || !strings.HasPrefix(joined, "-F /dev/null") || !strings.Contains(joined, "ClearAllForwardings=yes") || strings.Index(joined, "ProxyCommand=/usr/bin/false") > strings.Index(joined, "ProxyCommand=unexpected") {
		t.Fatal(args)
	}
}

func TestStartInFolderRunsTheCommandThere(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	const gone = "That folder no longer exists. If it was a worktree, run git worktree prune."
	run := func(folder string) string {
		cmd := exec.Command("/bin/sh", "-c", startInFolder(folder, "pwd"))
		cmd.Dir = root
		output, err := cmd.Output()
		if err != nil {
			t.Fatal(err)
		}
		return strings.TrimSuffix(string(output), "\n")
	}

	for _, name := range []string{"with space", "it's", "$(touch pwned)", "`touch pwned`", "-P", `back\slash\'; touch pwned; '`} {
		folder := filepath.Join(root, name)
		if err := os.Mkdir(folder, 0700); err != nil {
			t.Fatal(err)
		}
		if got := run(folder); got != folder {
			t.Errorf("%q started in %q", name, got)
		}
	}
	if _, err := os.Stat(filepath.Join(root, "pwned")); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("the folder name was run as a command", err)
	}
	// A missing folder says so and still starts the session.
	if got := run(filepath.Join(root, "missing")); got != gone+"\n"+root {
		t.Fatalf("missing folder: %q", got)
	}
}
