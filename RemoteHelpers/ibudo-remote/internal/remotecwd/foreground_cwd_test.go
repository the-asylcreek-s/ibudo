package remotecwd

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"ibudo-remote/foreground"
	"ibudo-remote/procinfo"
)

func TestForegroundWithCWDNamesTheShellInFrontOfTheAnchor(t *testing.T) {
	t.Parallel()
	const subshellPID = 5000
	service := NewService(DefaultNamespace(t.TempDir()), filepath.Join(t.TempDir(), "cwd.sock"), func(Event) bool { return true })
	kernel := newFakeKernel()
	kernel.attach(service.anchors)
	anchor := shellProcess(4242)
	kernel.set(anchor)
	if err := service.anchors.register(anchorLocator, anchor); err != nil {
		t.Fatal(err)
	}
	subshell := procinfo.Info{PID: subshellPID, PPID: 4242, PGID: subshellPID, UID: os.Geteuid(), EUID: os.Geteuid(), TTY: 7, TPGID: subshellPID, Start: "100.000010"}
	kernel.set(subshell)
	directories := map[int]string{4242: "/home/anchor", subshellPID: "/srv/sub"}
	executables := map[int]string{4242: "/bin/zsh", subshellPID: "/bin/bash"}
	reads := foreground.CWDKernel{
		Read:       kernel.read,
		Cwd:        func(pid int) (string, error) { return directories[pid], nil },
		Executable: func(pid int) (string, error) { return executables[pid], nil },
		IsDir:      func(string) bool { return true },
		EUID:       os.Geteuid(),
	}
	cwdOf := func() string {
		t.Helper()
		process, _, err := service.ForegroundWithCWD(anchorLocator, reads)
		if err != nil {
			t.Fatal(err)
		}
		return process.CWD
	}

	// The subshell is in front of an anchored shell that never reported.
	anchor.TPGID = subshellPID
	kernel.set(anchor)
	kernel.groups[subshellPID] = []procinfo.Info{subshell}
	if got := cwdOf(); got != "/srv/sub" {
		t.Fatalf("subshell in front, no reporter: cwd = %q", got)
	}
	// The anchored shell is in front and has no reports: the kernel is the only source.
	anchor.TPGID = 4242
	kernel.set(anchor)
	kernel.groups[4242] = []procinfo.Info{anchor}
	if got := cwdOf(); got != "/home/anchor" {
		t.Fatalf("anchored shell in front, no reporter: cwd = %q", got)
	}
	// Once the anchored shell has an authenticated report, it is in front: its report stands.
	if result := service.admission.Accept(Report{ReporterInstanceID: "reporter", Shell: Zsh, Path: "/home/anchor"}); result.Kind != AdmittedValid {
		t.Fatalf("report not admitted: %+v", result)
	}
	if got := cwdOf(); got != "" {
		t.Fatalf("reporting shell in front: cwd = %q, want none", got)
	}
	// With the subshell in front again, the kernel names it.
	anchor.TPGID = subshellPID
	kernel.set(anchor)
	if got := cwdOf(); got != "/srv/sub" {
		t.Fatalf("subshell in front of a reporting shell: cwd = %q", got)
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
