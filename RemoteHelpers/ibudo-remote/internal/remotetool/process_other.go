//go:build !darwin

package remotetool

import (
	"context"
	"os/exec"
	"strconv"
	"strings"
)

// observeProcesses asks ps; Linux hosts have no cheaper portable source of the "+" state.
func observeProcesses(pids []int) (map[int]observedProcess, bool) {
	ids := make([]string, len(pids))
	for i, pid := range pids {
		ids[i] = strconv.Itoa(pid)
	}
	ctx, cancel := context.WithTimeout(context.Background(), psTimeout)
	defer cancel()
	var output boundedOutput
	cmd := exec.CommandContext(ctx, "ps", "-p", strings.Join(ids, ","), "-o", "pid=,ppid=,uid=,stat=")
	cmd.Stdout = &output
	if cmd.Run() != nil {
		return nil, false
	}
	processes := map[int]observedProcess{}
	for _, line := range strings.Split(output.String(), "\n") {
		fields := strings.Fields(line)
		if len(fields) != 4 {
			continue
		}
		pid, e1 := strconv.Atoi(fields[0])
		parent, e2 := strconv.Atoi(fields[1])
		owner, e3 := strconv.Atoi(fields[2])
		if e1 != nil || e2 != nil || e3 != nil {
			return nil, false
		}
		processes[pid] = observedProcess{parent, owner, strings.Contains(fields[3], "+")}
	}
	return processes, true
}
