package toolpath

import (
	"context"
	"os"
	"os/exec"
	"strings"
)

// TmuxCommand builds a tmux client invocation that never starts a server (-N) and carries a
// minimal environment, because tmux sends the client environment to the server. Callers pass
// the socket (-S) and the command in args.
func TmuxCommand(ctx context.Context, binary string, args ...string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, binary, append([]string{"-u", "-N"}, args...)...)
	cmd.Env = tmuxEnvironment(os.Environ())
	return cmd
}

func tmuxEnvironment(environ []string) []string {
	var env []string
	for _, entry := range environ {
		name, _, _ := strings.Cut(entry, "=")
		switch name {
		case "PATH", "HOME", "USER", "LOGNAME", "LANG", "TMUX_TMPDIR", "TERM":
			env = append(env, entry)
		default:
			if strings.HasPrefix(name, "LC_") {
				env = append(env, entry)
			}
		}
	}
	return env
}
