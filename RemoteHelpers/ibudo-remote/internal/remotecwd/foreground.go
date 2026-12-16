package remotecwd

import (
	"errors"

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
// fallback is empty while the anchored shell reports its own directory (an authenticated report
// exists) and is in front, and while tmux or nvim is.
func (service *Service) ForegroundWithCWD(locator string, kernel foreground.CWDKernel) (ForegroundProcess, procinfo.Info, error) {
	info, shell, err := service.anchors.foregroundWithShell(locator)
	if err != nil {
		return ForegroundProcess{}, procinfo.Info{}, err
	}
	process := NewForegroundProcess(info)
	process.CWD = kernel.KernelCWD(info, shell, service.admission.HasReporter())
	return process, info, nil
}

// HasReporter reports whether a reporter has been admitted for the current configuration.
func (admission *Admission) HasReporter() bool {
	admission.mu.Lock()
	defer admission.mu.Unlock()
	return admission.active != ""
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
