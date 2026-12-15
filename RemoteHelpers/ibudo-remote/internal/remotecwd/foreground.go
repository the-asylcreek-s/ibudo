package remotecwd

import (
	"errors"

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
}

func NewForegroundProcess(info procinfo.Info) ForegroundProcess {
	executable, _ := procinfo.Executable(info.PID)
	return ForegroundProcess{PID: info.PID, PPID: info.PPID, PGID: info.PGID, TTY: info.TTY, Executable: executable}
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
