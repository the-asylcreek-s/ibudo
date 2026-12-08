package sshprofile

import (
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
