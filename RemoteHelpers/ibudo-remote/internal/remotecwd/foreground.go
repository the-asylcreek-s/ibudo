package remotecwd

import (
	"errors"
	"strconv"
	"strings"

	"ibudo-remote/foreground"
	"ibudo-remote/procinfo"
)

const ForegroundMethod = "control.foreground"

// ForegroundProcess is the wire form of a pane's foreground process. Executable is empty when
// the kernel does not reveal it.
type ForegroundProcess struct {
	PID        int    `json:"pid"`
	PPID       int    `json:"ppid"`
	PGID       int    `json:"pgid"`
	TTY        uint64 `json:"tty"`
	Executable string `json:"executable,omitempty"`
	// CWD is the kernel working directory of the shell in front when that shell is not the
	// pane's reporting shell. Empty means the reported directory, if any, stays in effect. An
	// older helper never sets it.
	CWD string `json:"cwd,omitempty"`
}

func NewForegroundProcess(info procinfo.Info) ForegroundProcess {
	executable, _ := procinfo.Executable(info.PID)
	return ForegroundProcess{PID: info.PID, PPID: info.PPID, PGID: info.PGID, TTY: info.TTY, Executable: executable}
}

// ForegroundWithCWD is Foreground plus the kernel-CWD fallback, using kernel for the reads. The
// fallback is empty while the reporting shell is in front, and while tmux or nvim is.
//
// The anchor is the session launcher, not the interactive shell it starts, so the reporting
// shell is named by the admitted reporter instead. Without a reporter the anchor stands in.
func (service *Service) ForegroundWithCWD(locator string, kernel foreground.CWDKernel) (ForegroundProcess, procinfo.Info, error) {
	info, shell, err := service.anchors.foregroundWithShell(locator)
	if err != nil {
		return ForegroundProcess{}, procinfo.Info{}, err
	}
	reporter := service.admission.ReporterPID()
	if reporter > 0 {
		shell = reporter
	}
	process := NewForegroundProcess(info)
	process.CWD = kernel.KernelCWD(info, shell, reporter > 0)
	return process, info, nil
}

// ReporterPID is the pid of the shell whose reports are admitted, or 0 when none is. The
// integration script names each reporter "ibudo-$$-…", and reports are authenticated, so the
// pid is the reporting shell's own.
func (admission *Admission) ReporterPID() int {
	admission.mu.Lock()
	active := admission.active
	admission.mu.Unlock()
	fields := strings.Split(active, "-")
	if len(fields) < 2 || fields[0] != "ibudo" {
		return 0
	}
	pid, err := strconv.Atoi(fields[1])
	if err != nil || pid <= 0 {
		return 0
	}
	return pid
}

// ForegroundErrorCode names a Foreground failure on the wire.
func ForegroundErrorCode(err error) string {
	switch {
	case errors.Is(err, ErrNoAnchor):
		return "no_anchor"
	case errors.Is(err, ErrAnchorStale):
		return "anchor_stale"
	case errors.Is(err, ErrNoForeground):
		return "no_foreground"
	}
	return "foreground_unavailable"
}

// Foreground reads the foreground process for locator without a running service.
func Foreground(home, locator string) (procinfo.Info, error) {
	return newAnchorStore(DefaultNamespace(home)).foreground(locator)
}
