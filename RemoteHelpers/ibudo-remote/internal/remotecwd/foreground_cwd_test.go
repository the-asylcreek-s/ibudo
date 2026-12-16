package remotecwd

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"ibudo-remote/foreground"
	"ibudo-remote/procinfo"
)

func TestForegroundWithCWDNamesTheShellInFrontOfTheReportingShell(t *testing.T) {
	t.Parallel()
	// The anchor is the session launcher; the interactive shell is its child and reports as
	// "ibudo-<its pid>-…", as the integration script names it.
	const launcherPID, shellPID, subshellPID, jobPID = 4242, 4300, 5000, 6000
	service := NewService(DefaultNamespace(t.TempDir()), filepath.Join(t.TempDir(), "cwd.sock"), func(Event) bool { return true })
	kernel := newFakeKernel()
	kernel.attach(service.anchors)
	launcher := shellProcess(launcherPID)
	kernel.set(launcher)
	if err := service.anchors.register(anchorLocator, launcher); err != nil {
		t.Fatal(err)
	}
	child := func(pid, parent int) procinfo.Info {
		return procinfo.Info{PID: pid, PPID: parent, PGID: pid, UID: os.Geteuid(), EUID: os.Geteuid(), TTY: 7, TPGID: pid, Start: "100.000010"}
	}
	shell, subshell, job := child(shellPID, launcherPID), child(subshellPID, shellPID), child(jobPID, shellPID)
	for _, process := range []procinfo.Info{shell, subshell, job} {
		kernel.set(process)
		kernel.groups[process.PID] = []procinfo.Info{process}
	}
	directories := map[int]string{launcherPID: "/home", shellPID: "/home/shell", subshellPID: "/srv/sub", jobPID: "/srv/job"}
	executables := map[int]string{launcherPID: "/bin/sh", shellPID: "/bin/zsh", subshellPID: "/bin/bash", jobPID: "/usr/bin/make"}
	reads := foreground.CWDKernel{
		Read:       kernel.read,
		Cwd:        func(pid int) (string, error) { return directories[pid], nil },
		Executable: func(pid int) (string, error) { return executables[pid], nil },
		IsDir:      func(string) bool { return true },
		EUID:       os.Geteuid(),
	}
	cwdWith := func(front int) string {
		t.Helper()
		launcher.TPGID = front
		kernel.set(launcher)
		process, _, err := service.ForegroundWithCWD(anchorLocator, reads)
		if err != nil {
			t.Fatal(err)
		}
		return process.CWD
	}

	// No reporter: the kernel names whichever shell is in front.
	if got := cwdWith(shellPID); got != "/home/shell" {
		t.Fatalf("shell in front, no reporter: cwd = %q", got)
	}
	if result := service.admission.Accept(Report{ReporterInstanceID: "ibudo-4300-17-3", Shell: Zsh, Path: "/home/shell"}); result.Kind != AdmittedValid {
		t.Fatalf("report not admitted: %+v", result)
	}
	// The reporting shell in front, or a job it runs, keeps its report.
	if got := cwdWith(shellPID); got != "" {
		t.Fatalf("reporting shell in front: cwd = %q, want none", got)
	}
	if got := cwdWith(jobPID); got != "" {
		t.Fatalf("job of the reporting shell in front: cwd = %q, want none", got)
	}
	// A subshell that reports nothing is named by the kernel.
	if got := cwdWith(subshellPID); got != "/srv/sub" {
		t.Fatalf("subshell in front of the reporting shell: cwd = %q", got)
	}
}

func TestReporterPIDComesFromTheInstanceName(t *testing.T) {
	t.Parallel()
	for name, want := range map[string]int{"ibudo-4300-17-3": 4300, "ibudo-x-1-2": 0, "reporter": 0, "ibudo-0-1-2": 0} {
		admission := NewAdmission()
		if result := admission.Accept(Report{ReporterInstanceID: name, Shell: Zsh, Path: "/home"}); result.Kind != AdmittedValid {
			t.Fatalf("%s: report not admitted: %+v", name, result)
		}
		if got := admission.ReporterPID(); got != want {
			t.Fatalf("%s: ReporterPID = %d, want %d", name, got, want)
		}
	}
	if got := NewAdmission().ReporterPID(); got != 0 {
		t.Fatalf("no reporter: ReporterPID = %d", got)
	}
}

func TestForegroundProcessWithoutCWDStaysOffTheWire(t *testing.T) {
	t.Parallel()
	encoded, err := json.Marshal(ForegroundProcess{PID: 7, PGID: 7})
	if err != nil {
		t.Fatal(err)
	}
	if string(encoded) != `{"pid":7,"ppid":0,"pgid":7,"tty":0}` {
		t.Fatalf("encoded %s", encoded)
	}
}
