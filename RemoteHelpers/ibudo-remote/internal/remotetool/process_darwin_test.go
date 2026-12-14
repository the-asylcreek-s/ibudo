//go:build darwin

package remotetool

import (
	"os"
	"os/exec"
	"strconv"
	"strings"
	"testing"
)

// The sysctl offsets must agree with what ps reports for the same processes.
func TestKernProcMatchesPS(t *testing.T) {
	out, err := exec.Command("ps", "-ax", "-o", "pid=,ppid=,uid=,stat=").Output()
	if err != nil {
		t.Skip("ps unavailable")
	}
	compared, plus := 0, 0
	for _, line := range strings.Split(string(out), "\n") {
		fields := strings.Fields(line)
		if len(fields) != 4 {
			continue
		}
		pid, _ := strconv.Atoi(fields[0])
		parent, _ := strconv.Atoi(fields[1])
		owner, _ := strconv.Atoi(fields[2])
		got, ok := kernProc(pid)
		if !ok {
			continue // exited, or not readable
		}
		want := observedProcess{parent, owner, strings.Contains(fields[3], "+")}
		if got != want {
			// A live process (e.g. a sibling test or shell job) can switch foreground groups
			// between `ps -ax` and `kernProc`. Re-sample that single PID before failing.
			recheck, err := exec.Command("ps", "-p", strconv.Itoa(pid), "-o", "ppid=,uid=,stat=").Output()
			if err != nil {
				continue // exited
			}
			reFields := strings.Fields(string(recheck))
			if len(reFields) != 3 {
				continue
			}
			reParent, _ := strconv.Atoi(reFields[0])
			reOwner, _ := strconv.Atoi(reFields[1])
			reWant := observedProcess{reParent, reOwner, strings.Contains(reFields[2], "+")}
			reGot, ok := kernProc(pid)
			if !ok {
				continue
			}
			if reGot != reWant && got != reWant {
				t.Errorf("pid %d: sysctl %+v, ps %+v (%s)", pid, reGot, reWant, reFields[2])
			}
		}
		compared++
		if want.foreground {
			plus++
		}
	}
	if compared < 10 {
		t.Fatalf("compared only %d processes", compared)
	}
	t.Logf("compared %d processes, %d foreground", compared, plus)
	if _, ok := kernProc(os.Getpid()); !ok {
		t.Fatal("own process not readable")
	}
	if _, ok := kernProc(2147483000); ok {
		t.Fatal("missing process reported present")
	}
}
